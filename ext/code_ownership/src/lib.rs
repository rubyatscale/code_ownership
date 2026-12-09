use std::{
    collections::HashMap,
    env,
    path::PathBuf,
    sync::{
        Mutex, PoisonError,
        atomic::{AtomicU64, Ordering},
    },
};

use codeowners::runner::{self, RunConfig};
use magnus::{Error, IntoValue, Ruby, Value, function, prelude::*};
use rayon::{ThreadPool, ThreadPoolBuildError, ThreadPoolBuilder};

/// The process that built a pool: its pid, and how many forks separate it from the process that loaded the extension.
type Owner = (u32, u64);

static POOL: Mutex<Option<(Owner, &'static ThreadPool)>> = Mutex::new(None);

/// Bumped in every forked child. The pid alone can't tell a child from the pool's owner, because a child can be given
/// the pid of an ancestor that built a pool and has since exited.
static FORKS: AtomicU64 = AtomicU64::new(0);

#[cfg(unix)]
extern "C" fn count_fork() {
    FORKS.fetch_add(1, Ordering::Relaxed);
}

/// A forked child inherits its parent's pool without the pool's threads, so work sent there never runs
/// (rayon-rs/rayon#708). The inherited pool is leaked: dropping it wakes workers through locks the fork may
/// have copied while held. `op` runs on a pool thread, so build Ruby objects only after this returns.
fn in_process_pool<R: Send>(ruby: &Ruby, op: impl FnOnce() -> R + Send) -> Result<R, Error> {
    let pool = process_pool().map_err(|e| Error::new(ruby.exception_runtime_error(), e.to_string()))?;
    Ok(pool.install(op))
}

fn process_pool() -> Result<&'static ThreadPool, ThreadPoolBuildError> {
    let current: Owner = (std::process::id(), FORKS.load(Ordering::Relaxed));
    let mut slot = POOL.lock().unwrap_or_else(PoisonError::into_inner);
    match *slot {
        Some((owner, pool)) if owner == current => Ok(pool),
        _ => {
            let pool = ThreadPoolBuilder::new()
                // Linux keeps only the first 15 bytes of a thread name.
                .thread_name(|index| format!("codeowners-{index}"))
                .build()?;
            let pool: &'static ThreadPool = Box::leak(Box::new(pool));
            *slot = Some((current, pool));
            Ok(pool)
        }
    }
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

/// Like `teams_for_files`, but runs on the calling thread instead of the process pool.
fn teams_for_files_on_calling_thread(ruby: &Ruby, file_paths: Vec<String>) -> Result<Value, Error> {
    let run_config = build_run_config();
    match runner::shared_teams_for_files_from_codeowners(&run_config, &file_paths) {
        Ok(path_teams) => {
            let teams_map: HashMap<String, Option<Team>> = path_teams
                .into_iter()
                .map(|(path, team)| {
                    let team = team.map(|found_team| Team {
                        team_name: found_team.name.to_string(),
                        team_config_yml: found_team.name.to_string(),
                        reasons: vec![],
                    });
                    (path, team)
                })
                .collect();
            Ok(ruby.hash_from_iter(teams_map).into_value_with(ruby))
        }
        Err(e) => Err(Error::new(ruby.exception_runtime_error(), e.to_string())),
    }
}

/// Like `for_file`, but runs on the calling thread instead of the process pool.
fn for_file_on_calling_thread(ruby: &Ruby, file_path: String) -> Result<Option<Value>, Error> {
    let run_config = build_run_config();
    match runner::file_owner_for_file(&run_config, &file_path) {
        Ok(Some(owner)) => {
            let team = Team {
                team_name: owner.team.name,
                team_config_yml: owner.team_config_file_path.to_string(),
                reasons: owner.sources.iter().map(|source| source.to_string()).collect(),
            };
            Ok(Some(team.into_value_with(ruby)))
        }
        Ok(None) => Ok(None),
        Err(e) => Err(Error::new(ruby.exception_runtime_error(), e.to_string())),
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

#[cfg(unix)]
fn count_forks() {
    // SAFETY: `count_fork` only bumps an atomic, which is async-signal-safe, as a forked child's handler must be. If
    // registration fails, the pid still distinguishes every child that doesn't reuse an ancestor's pid.
    unsafe {
        libc::pthread_atfork(None, None, Some(count_fork));
    }
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    #[cfg(unix)]
    count_forks();

    let module = ruby.define_module("RustCodeOwners")?;
    module.define_singleton_method("for_file", function!(for_file, 1))?;
    module.define_singleton_method("generate_and_validate", function!(generate_and_validate, 2))?;
    module.define_singleton_method("validate", function!(validate, 1))?;
    module.define_singleton_method("for_team", function!(for_team, 1))?;
    module.define_singleton_method("version", function!(version, 0))?;
    module.define_singleton_method("teams_for_files", function!(teams_for_files, 1))?;
    module.define_singleton_method("teams_for_files_on_calling_thread", function!(teams_for_files_on_calling_thread, 1))?;
    module.define_singleton_method("for_file_on_calling_thread", function!(for_file_on_calling_thread, 1))?;
    module.define_singleton_method("clear_team_cache", function!(clear_team_cache, 0))?;

    Ok(())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    // Both tests change `FORKS`, which a concurrent test would see.
    static SERIAL: Mutex<()> = Mutex::new(());

    #[test]
    fn a_forked_child_counts_its_fork() {
        let _serial = SERIAL.lock().unwrap_or_else(PoisonError::into_inner);
        count_forks();
        let parent_forks = FORKS.load(Ordering::Relaxed);

        // SAFETY: the child only reads an atomic and calls `_exit`, both async-signal-safe.
        match unsafe { libc::fork() } {
            -1 => panic!("fork failed: {}", std::io::Error::last_os_error()),
            0 => unsafe { libc::_exit(i32::from(FORKS.load(Ordering::Relaxed) != parent_forks + 1)) },
            child => {
                let mut status = 0;
                assert_eq!(unsafe { libc::waitpid(child, &mut status, 0) }, child);
                assert!(libc::WIFEXITED(status), "child didn't exit normally: {status}");
                assert_eq!(libc::WEXITSTATUS(status), 0, "the child's fork wasn't counted");
            }
        }
    }

    #[test]
    fn a_counted_fork_gets_a_new_pool_even_with_the_same_pid() {
        let _serial = SERIAL.lock().unwrap_or_else(PoisonError::into_inner);
        let pool = process_pool().unwrap();
        assert!(std::ptr::eq(pool, process_pool().unwrap()));

        count_fork();

        assert!(!std::ptr::eq(pool, process_pool().unwrap()));
    }
}
