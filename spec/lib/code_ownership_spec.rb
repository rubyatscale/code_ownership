# typed: false
# frozen_string_literal: true

RSpec.describe CodeOwnership do
  it "has a version number" do
    expect(CodeOwnership::VERSION).not_to be_nil
  end

  context "teams_for_files_from_codeowners" do
    subject { CodeOwnership.teams_for_files_from_codeowners(files) }

    let(:files) { ["app/services/my_file.rb"] }

    context "when config is not found" do
      let(:files) { ["app/javascript/[test]/test.js"] }

      it "raises an error" do
        expect { subject }.to raise_error(RuntimeError, /Can't open config file:/)
      end
    end

    context "with non-empty application" do
      before do
        create_non_empty_application
        # codeowners-rs is matching files against the codeowners file
        RustCodeOwners.generate_and_validate(nil, false)
      end

      context "when no ownership is found" do
        let(:files) { ["app/madeup/file.rb"] }

        it "properly assigns ownership" do
          expect(subject).to eq({ "app/madeup/file.rb" => nil })
        end
      end

      context "when file path starts with ./" do
        let(:files) { ["./app/javascript/[test]/test.js"] }

        it "properly assigns ownership" do
          expect(subject).to eq({ "./app/javascript/[test]/test.js" => nil })
        end
      end

      context "when ownership is found" do
        let(:files) { ["packs/my_pack/owned_file.rb"] }

        it "returns the correct team" do
          expect(subject).to eq({ "packs/my_pack/owned_file.rb" => CodeTeams.find("Bar") })
        end

        context "subsequent for_file utilizes cached team" do
          let(:files) { ["packs/my_pack/owned_file.rb", "packs/my_pack/owned_file2.rb"] }

          it "returns the correct team" do
            subject # caches paths -> teams
            allow(CodeOwnership::Private::TeamFinder).to receive(:native_for_file)
            expect(described_class.for_file("packs/my_pack/owned_file.rb")).to eq(CodeTeams.find("Bar"))
            expect(CodeOwnership::Private::TeamFinder).not_to have_received(:native_for_file)
          end
        end
      end

      context "when ownership is found but team is not found" do
        let(:file_path) { ["packs/my_pack/owned_file.rb"] }

        before do
          allow(CodeOwnership::Private::TeamFinder).to receive(:native_teams_for_files).and_return({ file_path.first => { team_name: "Made Up Team" } })
        end

        it "returns nil" do
          expect(subject).to eq({ "packs/my_pack/owned_file.rb" => nil })
        end
      end

      context "when ownership is found but team is not found and allow_raise is true" do
        let(:files) { ["packs/my_pack/owned_file.rb"] }

        before do
          allow(CodeOwnership::Private::TeamFinder).to receive(:native_teams_for_files).and_return({ files.first => { team_name: "Made Up Team" } })
        end

        it "raises an error" do
          expect { CodeOwnership.teams_for_files_from_codeowners(files, allow_raise: true) }.to raise_error(StandardError, /Could not find team with name:/)
        end
      end
    end
  end

  describe ".for_file_from_codeowners" do
    subject { CodeOwnership.for_file(file_path, from_codeowners: true) }

    context "when config is not found" do
      let(:file_path) { "app/javascript/[test]/test.js" }

      it "raises an error" do
        expect { subject }.to raise_error(RuntimeError, /Can't open config file:/)
      end
    end

    context "with non-empty application" do
      before do
        create_non_empty_application
        # codeowners-rs is matching files against the codeowners file
        RustCodeOwners.generate_and_validate(nil, false)
      end

      context "when no ownership is found" do
        let(:file_path) { "app/madeup/file.rb" }

        it "properly assigns ownership" do
          expect(subject).to be_nil
        end
      end

      context "when file path starts with ./" do
        let(:file_path) { "./app/javascript/[test]/test.js" }

        it "properly assigns ownership" do
          expect(subject).to be_nil
        end
      end

      context "when ownership is found" do
        let(:file_path) { "packs/my_pack/owned_file.rb" }

        it "returns the correct team" do
          expect(subject).to eq CodeTeams.find("Bar")
        end

        context "subsequent for_file utilizes cached team" do
          it "returns the correct team" do
            subject # caches path -> team
            allow(CodeOwnership::Private::TeamFinder).to receive(:native_for_file)
            expect(described_class.for_file(file_path)).to eq(CodeTeams.find("Bar"))
            expect(CodeOwnership::Private::TeamFinder).not_to have_received(:native_for_file)
          end
        end
      end

      context "when ownership is found but team is not found" do
        let(:file_path) { "packs/my_pack/owned_file.rb" }

        before do
          allow(CodeOwnership::Private::TeamFinder).to receive(:native_teams_for_files).and_return({ file_path => { team_name: "Made Up Team" } })
        end

        it "returns nil" do
          expect(subject).to be_nil
        end
      end

      context "when ownership is found but team is not found and allow_raise is true" do
        let(:file_path) { "packs/my_pack/owned_file.rb" }

        before do
          allow(CodeOwnership::Private::TeamFinder).to receive(:native_teams_for_files).and_return({ file_path => { team_name: "Made Up Team" } })
        end

        it "raises an error" do
          expect { CodeOwnership.for_file(file_path, from_codeowners: true, allow_raise: true) }.to raise_error(StandardError, /Could not find team with name:/)
        end
      end
    end
  end

  describe ".for_file" do
    subject { CodeOwnership.for_file(file_path) }

    context "when config is not found" do
      let(:file_path) { "app/javascript/[test]/test.js" }

      it "raises an error" do
        expect { subject }.to raise_error(RuntimeError, /Can't open config file:/)
      end
    end

    context "with non-empty application" do
      before do
        create_non_empty_application
        # codeowners-rs is matching files against the codeowners file for default path
        RustCodeOwners.generate_and_validate(nil, false)
      end

      context "when no ownership is found" do
        let(:file_path) { "app/madeup/file.rb" }

        it "properly assigns ownership" do
          expect(subject).to be_nil
        end
      end

      context "when file path starts with ./" do
        let(:file_path) { "./app/javascript/[test]/test.js" }

        it "properly assigns ownership" do
          expect(subject).to be_nil
        end
      end

      context "when ownership is found" do
        let(:file_path) { "packs/my_pack/owned_file.rb" }

        it "returns the correct team" do
          expect(subject).to eq CodeTeams.find("Bar")
        end

        context "when ownership is cached" do
          it "returns the correct team" do
            expect(subject).to eq CodeTeams.find("Bar")
            allow(CodeOwnership::Private::TeamFinder).to receive(:native_teams_for_files)
            expect(CodeOwnership.for_file(file_path)).to eq CodeTeams.find("Bar")
            expect(CodeOwnership::Private::TeamFinder).not_to have_received(:native_teams_for_files)
          end
        end
      end

      context "when ownership is found but team is not found" do
        let(:file_path) { "packs/my_pack/owned_file.rb" }

        before do
          allow(CodeOwnership::Private::TeamFinder).to receive(:native_teams_for_files).and_return({ file_path => { team_name: "Made Up Team" } })
        end

        it "returns nil by default" do
          expect(subject).to be_nil
        end
      end

      context "when ownership is found but team is not found and allow_raise is true" do
        let(:file_path) { "packs/my_pack/owned_file.rb" }

        it "raises an error when using from_codeowners path" do
          allow(CodeOwnership::Private::TeamFinder).to receive(:native_teams_for_files).and_return({ file_path => { team_name: "Made Up Team" } })
          expect { CodeOwnership.for_file(file_path, allow_raise: true) }.to raise_error(StandardError, /Could not find team with name:/)
        end

        it "raises an error when using single-file path" do
          allow(CodeOwnership::Private::TeamFinder).to receive(:native_for_file)
            .and_return({ team_name: "Made Up Team", team_config_yml: "config/teams/made_up_team.yml", reasons: [] })
          expect { CodeOwnership.for_file(file_path, from_codeowners: false, allow_raise: true) }.to raise_error(StandardError, /Could not find team with name:/)
        end
      end
    end
  end

  describe ".for_file with from_codeowners: false and package ownership" do
    subject { CodeOwnership.for_file(file_path, from_codeowners: false) }

    let(:file_path) { "packs/outer/inner/file.rb" }

    before do
      create_non_empty_application
      write_file("packs/outer/package.yml", "owner: Foo\n")
      write_file(file_path)
    end

    context "when the package sets metadata.owner" do
      before { write_file("packs/outer/inner/package.yml", { "metadata" => { "owner" => "Bar" } }.to_yaml) }

      it "returns the metadata owner" do
        expect(subject).to eq CodeTeams.find("Bar")
      end
    end

    context "when the package sets conflicting owners" do
      before { write_file("packs/outer/inner/package.yml", { "owner" => "Foo", "metadata" => { "owner" => "Bar" } }.to_yaml) }

      it "does not fall through to the enclosing package" do
        expect(subject).to be_nil
      end
    end
  end

  describe ".for_class" do
    subject { described_class.for_class(klass) }

    let(:klass) do
      described_class
    end
    let(:file_path) { "packs/my_pack/owned_file.rb" }

    before do
      allow(CodeOwnership::Private::FilePathFinder).to receive(:path_from_klass).and_return(file_path)
    end

    context "when the klass path is found" do
      before do
        create_non_empty_application
      end

      it "calls for_file with the correct file path" do
        subject
        expect(CodeOwnership::Private::FilePathFinder).to have_received(:path_from_klass).with(klass)
      end

      it "returns the correct team" do
        expect(subject).to eq CodeTeams.find("Bar")
      end
    end

    context "when the klass path is not found" do
      let(:file_path) { nil }

      it "returns nil" do
        expect(subject).to be_nil
      end
    end
  end

  describe ".for_package" do
    subject { described_class.for_package(package) }

    let(:package_yml_path) { "packs/my_pack/package.yml" }
    let(:package) do
      Packs::Pack.from(Pathname.new(package_yml_path).realpath)
    end

    before do
      create_non_empty_application
      write_file(package_yml_path, raw_hash.to_yaml)
    end

    context "with owner set" do
      let(:raw_hash) { { "owner" => "Bar" } }

      it "returns the correct team" do
        expect(subject).to eq CodeTeams.find("Bar")
      end
    end

    context "with metadata owner set" do
      let(:raw_hash) { { "metadata" => { "owner" => "Bar" } } }

      it "returns the correct team" do
        expect(subject).to eq CodeTeams.find("Bar")
      end
    end

    context "with no owner set" do
      let(:raw_hash) { {} }

      it "returns nil" do
        expect(subject).to be_nil
      end
    end

    context "with unknown owner" do
      let(:raw_hash) { { "owner" => "Does Not Exist" } }

      it "raises helpful error" do
        expect { subject }.to raise_error(StandardError, /Could not find team with name:/)
      end
    end

    context "with empty owner string" do
      let(:raw_hash) { { "owner" => "" } }

      it "raises helpful error" do
        expect { subject }.to raise_error(StandardError, /Could not find team with name:/)
      end
    end
  end

  describe ".for_backtrace" do
    before do
      create_files_with_defined_classes
      write_configuration
    end

    context "excluded_teams is not passed in as an input parameter" do
      it "finds the right team" do
        expect { MyFile.raise_error }.to raise_error do |ex|
          expect(described_class.for_backtrace(ex.backtrace)).to eq CodeTeams.find("Bar")
        end
      end
    end

    context "excluded_teams is passed in as an input parameter" do
      it "ignores the first part of the stack trace and finds the next viable owner" do
        expect { MyFile.raise_error }.to raise_error do |ex|
          team_to_exclude = CodeTeams.find("Bar")
          expect(described_class.for_backtrace(ex.backtrace, excluded_teams: [team_to_exclude])).to eq CodeTeams.find("Foo")
        end
      end
    end

    context "with nil backtrace" do
      it "returns nil" do
        expect(described_class.for_backtrace(nil)).to be_nil
      end
    end
  end

  describe ".first_owned_file_for_backtrace" do
    before do
      write_configuration
      create_files_with_defined_classes
    end

    context "excluded_teams is not passed in as an input parameter" do
      it "finds the right team" do
        expect { MyFile.raise_error }.to raise_error do |ex|
          expect(described_class.first_owned_file_for_backtrace(ex.backtrace)).to eq [CodeTeams.find("Bar"), "app/my_error.rb"]
        end
      end
    end

    context "excluded_teams is not passed in as an input parameter" do
      it "finds the right team" do
        expect { MyFile.raise_error }.to raise_error do |ex|
          team_to_exclude = CodeTeams.find("Bar")
          expect(described_class.first_owned_file_for_backtrace(ex.backtrace, excluded_teams: [team_to_exclude])).to eq [CodeTeams.find("Foo"), "app/my_file.rb"]
        end
      end
    end

    context "when nothing is owned" do
      it "returns nil" do
        expect { raise "bang!" }.to raise_error do |ex|
          expect(described_class.first_owned_file_for_backtrace(ex.backtrace)).to be_nil
        end
      end
    end

    context "with nil backtrace" do
      it "returns nil" do
        expect(described_class.first_owned_file_for_backtrace(nil)).to be_nil
      end
    end
  end

  describe ".version" do
    it "returns the version" do
      expect(described_class.version).to eq ["code_ownership version: #{CodeOwnership::VERSION}", "codeowners-rs version: #{RustCodeOwners.version}"]
    end
  end

  describe ".remove_file_annotation!" do
    subject(:remove_file_annotation) do
      CodeOwnership.remove_file_annotation!(filename)
      # Getting the owner gets stored in the cache, so after we remove the file annotation we want to bust the cache
      CodeOwnership.bust_caches!
    end

    before do
      write_file("config/teams/foo.yml", <<~CONTENTS)
        name: Foo
        github:
          team: '@MyOrg/foo-team'
      CONTENTS
      write_configuration
    end

    context "ruby file has no annotation" do
      let(:filename) { "app/my_file.rb" }

      before do
        write_file(filename, <<~CONTENTS)
          # Empty file
        CONTENTS
      end

      it "has no effect" do
        expect(File.read(filename)).to eq "# Empty file\n"

        remove_file_annotation

        expect(File.read(filename)).to eq "# Empty file\n"
      end
    end

    context "ruby file has annotation" do
      let(:filename) { "app/my_file.rb" }

      before do
        write_file(filename, <<~CONTENTS)
          # @team Foo

          # Some content
        CONTENTS

        RustCodeOwners.generate_and_validate(nil, false)
      end

      it "removes the annotation" do
        current_ownership = CodeOwnership.for_file(filename, from_codeowners: false)
        expect(current_ownership&.name).to eq "Foo"
        expect(File.read(filename)).to eq <<~RUBY
          # @team Foo

          # Some content
        RUBY

        remove_file_annotation

        new_ownership = CodeOwnership.for_file(filename, from_codeowners: false)
        expect(new_ownership).to eq nil
        expected_output = <<~RUBY
          # Some content
        RUBY

        expect(File.read(filename)).to eq expected_output
      end
    end

    context "javascript file has annotation" do
      let(:filename) { "app/my_file.jsx" }

      before do
        write_file(filename, <<~CONTENTS)
          // @team Foo

          // Some content
        CONTENTS

        RustCodeOwners.generate_and_validate(nil, false)
      end

      it "removes the annotation" do
        current_ownership = CodeOwnership.for_file(filename, from_codeowners: false)
        expect(current_ownership&.name).to eq "Foo"
        expect(File.read(filename)).to eq <<~JAVASCRIPT
          // @team Foo

          // Some content
        JAVASCRIPT

        remove_file_annotation

        new_ownership = CodeOwnership.for_file(filename, from_codeowners: false)
        expect(new_ownership).to eq nil
        expected_output = <<~JAVASCRIPT
          // Some content
        JAVASCRIPT

        expect(File.read(filename)).to eq expected_output
      end
    end

    context "haml has annotation (only verifies file is changed, the current implementation doesn't verify haml files)" do
      let(:filename) { "app/views/my_file.html.haml" }

      before do
        write_file(filename, <<~CONTENTS)
          -# @team Foo

          -# Some content
        CONTENTS
      end

      it "removes the annotation" do
        expect(File.read(filename)).to eq <<~HAML
          -# @team Foo

          -# Some content
        HAML

        remove_file_annotation

        expected_output = <<~HAML
          -# Some content
        HAML

        expect(File.read(filename)).to eq expected_output
      end
    end

    context "file has new lines after the annotation" do
      let(:filename) { "app/my_file.rb" }

      before do
        write_file(filename, <<~CONTENTS)
          # @team Foo


          # Some content


          # Some other content
        CONTENTS
      end

      it "removes the annotation and the leading new lines" do
        expect(File.read(filename)).to eq <<~RUBY
          # @team Foo


          # Some content


          # Some other content
        RUBY

        remove_file_annotation

        expected_output = <<~RUBY
          # Some content


          # Some other content
        RUBY

        expect(File.read(filename)).to eq expected_output
      end
    end
  end

  describe ".validate!" do
    context "when the CODEOWNERS file is out of date" do
      before do
        create_non_empty_application
        RustCodeOwners.generate_and_validate(nil, false)
        # Add a new annotated file to make the CODEOWNERS file out of date
        write_file("packs/my_pack/new_file.rb", "# @team Bar\nclass NewFile; end\n")
      end

      it "raises an error referencing bin/codeownership validate" do
        expect { CodeOwnership.validate!(autocorrect: false) }.to raise_error(
          RuntimeError,
          /Run `bin\/codeownership validate/
        )
      end

      it "does not reference the standalone codeowners CLI" do
        expect { CodeOwnership.validate!(autocorrect: false) }.to raise_error(RuntimeError) do |error|
          expect(error.message).not_to include("`codeowners generate`")
        end
      end

      it "includes the required CODEOWNERS changes after the headline" do
        expect { CodeOwnership.validate!(autocorrect: false) }.to raise_error(RuntimeError) do |error|
          expect(error.message).to match(/CODEOWNERS out of date.*The following changes are required \(- current, \+ expected\):/m)
          expect(error.message).to include("\n+/packs/my_pack/new_file.rb @MyOrg/bar-team")
        end
      end

      it "regenerates the CODEOWNERS file when autocorrecting" do
        expect { CodeOwnership.validate!(stage_changes: false) }.not_to raise_error
        expect(codeowners_path.read).to include("/packs/my_pack/new_file.rb @MyOrg/bar-team")
        expect { CodeOwnership.validate!(autocorrect: false) }.not_to raise_error
      end
    end

    context "when the project is a git repository" do
      let(:staged_files) { %x(git diff --cached --name-only).lines(chomp: true) }

      before do
        create_non_empty_application
        system("git", "init", "--quiet", exception: true)
      end

      it "stages the CODEOWNERS file by default" do
        CodeOwnership.validate!
        expect(staged_files).to eq [".github/CODEOWNERS"]
      end

      it "does not stage the CODEOWNERS file when stage_changes is false" do
        CodeOwnership.validate!(stage_changes: false)
        expect(codeowners_path).to exist
        expect(staged_files).to be_empty
      end
    end

    ["", "# no keys yet\n", "---\n"].each do |contents|
      context "when a package.yml is #{contents.inspect}" do
        before do
          write_configuration(owned_globs: ["packs/**/*.rb"])
          write_file("config/teams/bar.yml", <<~CONTENTS)
            name: Bar
            github:
              team: '@MyOrg/bar-team'
          CONTENTS
          write_file("packs/empty_pack/package.yml", contents)
          write_file("packs/empty_pack/owned_file.rb", "# @team Bar\nclass OwnedFile; end\n")
        end

        it "passes validation" do
          expect { CodeOwnership.validate!(stage_changes: false) }.not_to raise_error
        end

        it "leaves ownership to the annotation without printing a parse error" do
          owner = nil
          # for_file falls back to the annotation when package.yml fails to parse, and only prints the error.
          expect { owner = CodeOwnership.for_file("packs/empty_pack/owned_file.rb", from_codeowners: false) }
            .not_to output.to_stderr_from_any_process
          expect(owner).to eq CodeTeams.find("Bar")
        end
      end
    end
  end

  describe ".bust_caches!" do
    let(:file_path) { "app/services/thing.rb" }

    def write_team(name, owned_globs: [])
      config = { "name" => name, "github" => { "team" => "@MyOrg/#{name.downcase}-team" }, "owned_globs" => owned_globs }
      write_file("config/teams/#{name.downcase}.yml", config.to_yaml)
    end

    before do
      write_configuration
      write_file(file_path)
      write_team("Foo", owned_globs: ["app/services/**"])
      write_team("Bar")
    end

    it "makes a team file change visible to for_file within one process" do
      expect(CodeOwnership.for_file(file_path, from_codeowners: false)).to eq CodeTeams.find("Foo")

      write_team("Foo")
      write_team("Bar", owned_globs: ["app/services/**"])
      CodeOwnership.bust_caches!

      expect(CodeOwnership.for_file(file_path, from_codeowners: false)).to eq CodeTeams.find("Bar")
    end
  end
end
