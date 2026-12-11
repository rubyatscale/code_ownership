# typed: strict
# frozen_string_literal: true

module CodeOwnership
  module Private
    module TeamFinder
      extend T::Sig

      sig { params(file_path: String, allow_raise: T::Boolean).returns(T.nilable(CodeTeams::Team)) }
      def self.for_file(file_path, allow_raise: false)
        return nil if file_path.start_with?("./")

        return FilePathTeamCache.get(file_path) if FilePathTeamCache.cached?(file_path)

        result = T.let(native_for_file(file_path), T.nilable(FileOwnershipDetails))

        if result.nil?
          FilePathTeamCache.set(file_path, nil)
        else
          FilePathTeamCache.set(file_path, T.let(find_team!(result[:team_name], allow_raise: allow_raise), T.nilable(CodeTeams::Team)))
        end

        FilePathTeamCache.get(file_path)
      end

      sig { params(files: T::Array[String], allow_raise: T::Boolean).returns(T::Hash[String, T.nilable(CodeTeams::Team)]) }
      def self.teams_for_files(files, allow_raise: false)
        result = {}

        # Collect cached results and identify non-cached files
        not_cached_files = []
        files.each do |file_path|
          if FilePathTeamCache.cached?(file_path)
            result[file_path] = FilePathTeamCache.get(file_path)
          else
            not_cached_files << file_path
          end
        end

        return result if not_cached_files.empty?

        # Process non-cached files
        native_teams_for_files(not_cached_files).each do |path_team|
          file_path, team = path_team
          found_team = team ? find_team!(team[:team_name], allow_raise: allow_raise) : nil
          FilePathTeamCache.set(file_path, found_team)
          result[file_path] = found_team
        end

        result
      end

      sig { params(files: T::Array[String]).returns(T::Hash[String, T.nilable(T::Hash[Symbol, T.untyped])]) }
      def self.native_teams_for_files(files)
        if CodeOwnership.calling_thread_lookups
          ::RustCodeOwners.teams_for_files_on_calling_thread(files)
        else
          ::RustCodeOwners.teams_for_files(files)
        end
      end

      sig { params(file: String).returns(T.nilable(FileOwnershipDetails)) }
      def self.native_for_file(file)
        if CodeOwnership.calling_thread_lookups
          ::RustCodeOwners.for_file_on_calling_thread(file)
        else
          ::RustCodeOwners.for_file(file)
        end
      end

      sig { params(klass: T.nilable(T.any(T::Class[T.anything], T::Module[T.anything]))).returns(T.nilable(::CodeTeams::Team)) }
      def self.for_class(klass)
        file_path = FilePathFinder.path_from_klass(klass)
        return nil if file_path.nil?

        for_file(file_path)
      end

      sig { params(package: Packs::Pack).returns(T.nilable(::CodeTeams::Team)) }
      def self.for_package(package)
        owner_name = package.raw_hash["owner"] || package.metadata["owner"]
        return nil if owner_name.nil?

        find_team!(owner_name, allow_raise: true)
      end

      sig { params(backtrace: T.nilable(T::Array[String]), excluded_teams: T::Array[::CodeTeams::Team]).returns(T.nilable(::CodeTeams::Team)) }
      def self.for_backtrace(backtrace, excluded_teams: [])
        first_owned_file_for_backtrace(backtrace, excluded_teams: excluded_teams)&.first
      end

      sig { params(backtrace: T.nilable(T::Array[String]), excluded_teams: T::Array[::CodeTeams::Team]).returns(T.nilable([::CodeTeams::Team, String])) }
      def self.first_owned_file_for_backtrace(backtrace, excluded_teams: [])
        FilePathFinder.from_backtrace(backtrace).each do |file|
          team = for_file(file)
          if team && !excluded_teams.include?(team)
            return [team, file]
          end
        end

        nil
      end

      sig { params(team_name: String, allow_raise: T::Boolean).returns(T.nilable(CodeTeams::Team)) }
      def self.find_team!(team_name, allow_raise: false)
        team = CodeTeams.find(team_name)
        if team.nil? && allow_raise
          raise(StandardError, "Could not find team with name: `#{team_name}`. Make sure the team is one of `#{CodeTeams.all.map(&:name).sort}`")
        end

        team
      end

      private_class_method(:find_team!)
    end
  end
end
