# typed: false
# frozen_string_literal: true

RSpec.describe CodeOwnership, "calling thread lookups" do
  describe "RustCodeOwners calling-thread functions" do
    before do
      create_non_empty_application
      RustCodeOwners.generate_and_validate(nil, false)
    end

    let(:files) do
      [
        "packs/my_pack/owned_file.rb",
        "app/services/bar_stuff/thing.rb",
        "directory/owner/(my_folder)/some_other_file.ts",
        "app/madeup/file.rb",
      ]
    end

    it "returns what teams_for_files does" do
      result = RustCodeOwners.teams_for_files_on_calling_thread(files)

      expect(result.transform_values { |team| team&.dig(:team_name) }).to eq(
        "packs/my_pack/owned_file.rb" => "Bar",
        "app/services/bar_stuff/thing.rb" => "Bar",
        "directory/owner/(my_folder)/some_other_file.ts" => "Foo",
        "app/madeup/file.rb" => nil
      )
      expect(result).to eq(RustCodeOwners.teams_for_files(files))
    end

    it "returns what for_file does" do
      files.each do |file|
        expect(RustCodeOwners.for_file_on_calling_thread(file)).to eq(RustCodeOwners.for_file(file))
      end
    end
  end

  describe "CodeOwnership.calling_thread_lookups" do
    around do |example|
      previous = CodeOwnership.calling_thread_lookups
      example.run
    ensure
      CodeOwnership.calling_thread_lookups = previous
    end

    before do
      create_non_empty_application
      RustCodeOwners.generate_and_validate(nil, false)
    end

    let(:files) { ["packs/my_pack/owned_file.rb", "app/services/bar_stuff/thing.rb", "app/madeup/file.rb"] }

    it "is off by default" do
      expect(CodeOwnership.calling_thread_lookups).to be(false)
    end

    context "when on" do
      before { CodeOwnership.calling_thread_lookups = true }

      it "looks files up from CODEOWNERS on the calling thread" do
        expect(RustCodeOwners).to receive(:teams_for_files_on_calling_thread).and_call_original
        expect(RustCodeOwners).not_to receive(:teams_for_files)

        teams = CodeOwnership.teams_for_files_from_codeowners(files)

        expect(teams.transform_values { |team| team&.name }).to eq(
          "packs/my_pack/owned_file.rb" => "Bar",
          "app/services/bar_stuff/thing.rb" => "Bar",
          "app/madeup/file.rb" => nil
        )
      end

      it "looks a file up without CODEOWNERS on the calling thread" do
        expect(RustCodeOwners).to receive(:for_file_on_calling_thread).with("packs/my_pack/owned_file.rb").and_call_original
        expect(RustCodeOwners).not_to receive(:for_file)

        expect(CodeOwnership.for_file("packs/my_pack/owned_file.rb", from_codeowners: false).name).to eq("Bar")
      end

      it "looks up verbose details on the calling thread" do
        expect(RustCodeOwners).to receive(:for_file_on_calling_thread).and_call_original
        expect(RustCodeOwners).not_to receive(:for_file)

        expect(CodeOwnership.for_file_verbose("packs/my_pack/owned_file.rb")[:team_name]).to eq("Bar")
      end

      it "sees an edited team file on any thread after bust_caches!" do
        file = "app/services/bar_stuff/thing.rb"
        expect(CodeOwnership.for_file(file).name).to eq("Bar")

        write_file("config/teams/bar.yml", <<~CONTENTS)
          name: Bar Renamed
          github:
            team: '@MyOrg/bar-team'
          owned_globs:
            - app/services/bar_stuff/**
        CONTENTS
        CodeOwnership.bust_caches!
        CodeTeams.bust_caches!

        expect(Thread.new { CodeOwnership.for_file(file)&.name }.value).to eq("Bar Renamed")
      end
    end

    context "when off" do
      before { CodeOwnership.calling_thread_lookups = false }

      it "uses the extension's pool" do
        expect(RustCodeOwners).to receive(:teams_for_files).and_call_original
        expect(RustCodeOwners).to receive(:for_file).at_least(:once).and_call_original
        expect(RustCodeOwners).not_to receive(:teams_for_files_on_calling_thread)
        expect(RustCodeOwners).not_to receive(:for_file_on_calling_thread)

        CodeOwnership.teams_for_files_from_codeowners(files)
        CodeOwnership.for_file(files.first, from_codeowners: false)
        CodeOwnership.for_file_verbose(files.first)
      end
    end

    it "returns the same results with the setting on and off" do
      write_file("packs/my_pack/package.yml", { "owner" => "Bar" }.to_yaml)
      package = Packs::Pack.from(Pathname.new("packs/my_pack/package.yml").realpath)
      allow(CodeOwnership::Private::FilePathFinder).to receive(:path_from_klass).and_return("packs/my_pack/owned_file.rb")
      backtrace = ["app/services/bar_stuff/thing.rb:1:in `x'", "packs/my_pack/owned_file.rb:2:in `y'"]

      written = Dir.glob("**/*", File::FNM_DOTMATCH, base: Dir.pwd).reject { |path| path == "." || path.end_with?("/.") }
      directories = written.select { |path| File.directory?(path) }
      inputs = written + directories.map { |dir| "#{dir}/" } + ["./packs/my_pack/owned_file.rb", "./", "app/missing/file.rb"] +
        [File.join(Dir.pwd, "packs/my_pack/owned_file.rb"), File.join(Dir.pwd, "app/missing/file.rb")]

      results = [false, true].map do |setting|
        CodeOwnership.calling_thread_lookups = setting
        collected = {}
        collect = -> (name, &block) do
          CodeOwnership.bust_caches!
          CodeTeams.bust_caches!
          collected[name] = block.call
        end

        collect.call(:for_file) { inputs.to_h { |file| [file, CodeOwnership.for_file(file)&.name] } }
        collect.call(:for_file_without_codeowners) { inputs.to_h { |file| [file, CodeOwnership.for_file(file, from_codeowners: false)&.name] } }
        collect.call(:teams_for_files) { CodeOwnership.teams_for_files_from_codeowners(inputs).transform_values { |team| team&.name } }
        collect.call(:for_file_verbose) { inputs.to_h { |file| [file, CodeOwnership.for_file_verbose(file)] } }
        collect.call(:for_backtrace) { CodeOwnership.for_backtrace(backtrace)&.name }
        collect.call(:first_owned_file_for_backtrace) { CodeOwnership.first_owned_file_for_backtrace(backtrace)&.then { |team, file| [team.name, file] } }
        collect.call(:for_class) { CodeOwnership.for_class(CodeOwnership)&.name }
        collect.call(:for_package) { CodeOwnership.for_package(package)&.name }
        collected
      end

      expect(results.first[:for_class]).to eq("Bar")
      expect(results.last).to eq(results.first)
    end
  end
end
