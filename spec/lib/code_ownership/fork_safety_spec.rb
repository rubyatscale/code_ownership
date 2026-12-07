# typed: false
# frozen_string_literal: true

require "json"

RSpec.describe CodeOwnership, "fork safety" do
  # Sorbet can't see methods defined in blocks, which doesn't matter for a helper in an untyped spec.
  def in_forked_child(timeout: 10) # rubocop:disable Sorbet/BlockMethodDefinition
    reader, writer = IO.pipe
    pid = fork do
      reader.close
      result = begin
        ["ok", yield]
      rescue Exception => e # rubocop:disable Lint/RescueException
        ["error", "#{e.class}: #{e.message}"]
      end
      writer.write(JSON.generate(result))
      writer.close
      exit!(0)
    end
    writer.close

    unless reader.wait_readable(timeout)
      Process.kill(:KILL, pid)
      raise "forked child did not finish within #{timeout}s"
    end

    data = reader.read
    raise "forked child exited without a result" if data.empty?

    status, value = JSON.parse(data)
    raise value if status == "error"

    value
  ensure
    Process.wait(pid) if pid
    reader&.close
  end

  context "when forked after the parent used the extension" do
    before do
      skip "fork is unavailable on this platform" unless Process.respond_to?(:fork)

      create_non_empty_application
      # Runs the extension's parallel work in the parent, as a preloading server does before forking workers.
      RustCodeOwners.generate_and_validate(nil, false)
    end

    it "looks up several files from CODEOWNERS" do
      files = ["packs/my_pack/owned_file.rb", "app/services/bar_stuff/thing.rb", "app/madeup/file.rb"]

      teams = in_forked_child do
        CodeOwnership.teams_for_files_from_codeowners(files).transform_values { |team| team&.name }
      end

      expect(teams).to eq(
        "packs/my_pack/owned_file.rb" => "Bar",
        "app/services/bar_stuff/thing.rb" => "Bar",
        "app/madeup/file.rb" => nil
      )
    end

    it "looks up a file without CODEOWNERS" do
      team = in_forked_child { CodeOwnership.for_file("packs/my_pack/owned_file.rb", from_codeowners: false)&.name }

      expect(team).to eq("Bar")
    end

    it "reports a team's ownership" do
      expect(in_forked_child { CodeOwnership.for_team("Bar") }).to eq(CodeOwnership.for_team("Bar"))
    end

    it "validates" do
      expect { in_forked_child { CodeOwnership.validate!(autocorrect: false) } }.not_to raise_error
    end

    it "validates and regenerates CODEOWNERS" do
      expect { in_forked_child { CodeOwnership.validate!(stage_changes: false) } }.not_to raise_error
    end
  end
end
