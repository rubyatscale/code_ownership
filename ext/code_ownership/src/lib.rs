use std::{
    collections::HashMap,
    env,
    path::PathBuf,
    sync::{Mutex, PoisonError},
};

use codeowners::runner::{self, RunConfig};
use magnus::{Error, IntoValue, Ruby, Value, function, prelude::*};
use rayon::{ThreadPool, ThreadPoolBuilder};

static POOL: Mutex<Option<(u32, &'static ThreadPool)>> = Mutex::new(None);

/// Runs `op` on a rayon pool built by the current process.
///
/// A forked child inherits its parent's pool but none of the pool's threads, so work sent there never runs
/// (rayon-rs/rayon#708). Each process builds its own pool instead. An inherited pool is leaked rather than
/// dropped, because dropping it wakes its workers through locks that the fork may have copied while held.
///
/// Build Ruby objects only after this returns: `op` runs on a pool thread, not a Ruby thread.
fn in_process_pool<R: Send>(ruby: &Ruby, op: impl FnOnce() -> R + Send) -> Result<R, Error> {
    let pid = std::process::id();
    let mut slot = POOL.lock().unwrap_or_else(PoisonError::into_inner);
    let pool = match *slot {
        Some((owner, pool)) if owner == pid => pool,
        _ => {
            let pool = ThreadPoolBuilder::new()
                .thread_name(|index| format!("code_ownership-{index}"))
                .build()
                .map_err(|e| Error::new(ruby.exception_runtime_error(), e.to_string()))?;
            let pool: &'static ThreadPool = Box::leak(Box::new(pool));
            *slot = Some((pid, pool));
            pool
        }
    };
    drop(slot);
    Ok(pool.install(op))
}

#[derive(Clone, Debug)]
pub struct Team {
    pub team_name: String,
    pub team_config_yml: String,
    pub reasons: Vec<String>,
}

impl IntoValue for Team {
    fn into_value_with(self, ruby: &Ruby) -> Value {
        ruby.hash_from_iter([
            (ruby.to_symbol("team_name"), self.team_name.into_value_with(ruby)),
            (ruby.to_symbol("team_config_yml"), self.team_config_yml.into_value_with(ruby)),
            (ruby.to_symbol("reasons"), self.reasons.into_value_with(ruby)),
        ])
        .into_value_with(ruby)
    }
}

fn for_team(ruby: &Ruby, team_name: String) -> Result<Value, Error> {
    let run_config = build_run_config();
    let team = in_process_pool(ruby, || runner::for_team(&run_config, &team_name))?;
    validate_result(ruby, &team)
}

fn teams_for_files(ruby: &Ruby, file_paths: Vec<String>) -> Result<Value, Error> {
    let run_config = build_run_config();
    let path_teams = in_process_pool(ruby, || runner::teams_for_files_from_codeowners(&run_config, &file_paths))?;
    match path_teams {
        Ok(path_teams) => {
            let mut teams_map: HashMap<String, Option<Team>> = HashMap::new();
            for (path, team) in path_teams {
                if let Some(found_team) = team {
                    teams_map.insert(path, Some(Team {
                        team_name: found_team.name.to_string(),
                        team_config_yml: found_team.name.to_string(),
                        reasons: vec![],
                    }));
                } else {
                    teams_map.insert(path, None);
                }
            }
            Ok(ruby.hash_from_iter(teams_map).into_value_with(ruby))
        }
        Err(e) => Err(Error::new(ruby.exception_runtime_error(), e.to_string())),
    }
}

fn for_file(ruby: &Ruby, file_path: String) -> Result<Option<Value>, Error> {
    let run_config = build_run_config();

    match in_process_pool(ruby, || runner::file_owner_for_file(&run_config, &file_path))? {
        Ok(owner) => {
            if let Some(owner) = owner {
            let team = Team {
                team_name: owner.team.name,
                team_config_yml: owner.team_config_file_path.to_string(),
                reasons: owner
                .sources
                .iter()
                .map(|source| source.to_string())
                .collect(),
            };
            Ok(Some(team.into_value_with(ruby)))
            } else {
                Ok(None)
            }
        }
        Err(e) => Err(Error::new(
            ruby.exception_runtime_error(),
            e.to_string(),
        )),
    }
}

fn version() -> String {
   runner::version()
}

fn clear_team_cache() {
    runner::clear_team_cache();
}

fn validate(ruby: &Ruby, files: Option<Vec<String>>) -> Result<Value, Error> {
    let run_config = build_run_config();
    let files_vec = files.unwrap_or_default();
    let run_result = in_process_pool(ruby, || runner::validate(&run_config, files_vec))?;
    validate_result(ruby, &run_result)
}

fn generate_and_validate(ruby: &Ruby, files: Option<Vec<String>>, git_stage: bool) -> Result<Value, Error> {
    let run_config = build_run_config();
    let files_vec = files.unwrap_or_default();
    let run_result = in_process_pool(ruby, || runner::generate_and_validate(&run_config, files_vec, git_stage))?;
    validate_result(ruby, &run_result)
}

fn validate_result(ruby: &Ruby, run_result: &runner::RunResult) -> Result<Value, Error> {
    if !run_result.validation_errors.is_empty() {
        // codeowners-rs reports the stale-CODEOWNERS diff via info_messages; the raise is our only channel for it.
        let messages: Vec<&str> = run_result
            .validation_errors
            .iter()
            .chain(&run_result.info_messages)
            .map(String::as_str)
            .collect();
        Err(Error::new(
            ruby.exception_runtime_error(),
            messages.join("\n"),
        ))
    } else if !run_result.io_errors.is_empty() {
        Err(Error::new(
            ruby.exception_runtime_error(),
            run_result.io_errors.join("\n"),
        ))
    } else {
        Ok(ruby.ary_from_iter(run_result.info_messages.iter().map(String::as_str)).into_value_with(ruby))
    }
}
fn build_run_config() -> RunConfig {
    let project_root = match env::current_dir() {
        Ok(path) => path,
        _ => PathBuf::from("."),
    };
    let config_path = project_root.join("config/code_ownership.yml");

    RunConfig {
        project_root,
        codeowners_file_path: None,
        config_path,
        no_cache: false,
        executable_name: Some("bin/codeownership validate".to_string()),
    }
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let module = ruby.define_module("RustCodeOwners")?;
    module.define_singleton_method("for_file", function!(for_file, 1))?;
    module.define_singleton_method("generate_and_validate", function!(generate_and_validate, 2))?;
    module.define_singleton_method("validate", function!(validate, 1))?;
    module.define_singleton_method("for_team", function!(for_team, 1))?;
    module.define_singleton_method("version", function!(version, 0))?;
    module.define_singleton_method("teams_for_files", function!(teams_for_files, 1))?;
    module.define_singleton_method("clear_team_cache", function!(clear_team_cache, 0))?;

    Ok(())
}
