# typed: false

class Hash
  def to_json(*_args); end
end

module RustCodeOwners
  class << self
    def for_file(file)
    end

    def generate_and_validate(files, git_stage)
    end

    def validate(files)
    end

    def for_team(team)
    end

    def version
    end

    def teams_for_files(files)
    end

    def teams_for_files_on_calling_thread(files)
    end

    def for_file_on_calling_thread(file)
    end

    sig { void }
    def clear_team_cache
    end
  end
end
