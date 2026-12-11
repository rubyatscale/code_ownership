# typed: false
# frozen_string_literal: true

require "json"

RSpec.describe CodeOwnership, "fork safety" do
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

  def native_thread_count # rubocop:disable Sorbet/BlockMethodDefinition
    return Dir.children("/proc/self/task").size if File.directory?("/proc/self/task")

    %x(ps -M -p #{Process.pid}).lines.size - 1
  end

  [false, true].each do |setting|
    context "with calling_thread_lookups #{setting}" do
      around do |example|
        previous = CodeOwnership.calling_thread_lookups
        CodeOwnership.calling_thread_lookups = setting
        example.run
      ensure
        CodeOwnership.calling_thread_lookups = previous
      end

      context "when forked after the parent used the extension" do
        before do
          skip "fork is unavailable on this platform" unless Process.respond_to?(:fork)

          create_non_empty_application
          # Starts the parent's pool before forking, as a preloading server would.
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

      context "when forked after the parent looked files up" do
        let(:boot_files) { ["packs/my_pack/owned_file.rb", "app/services/bar_stuff/thing.rb", "app/madeup/file.rb"] }
        # Files the parent didn't look up, so the child reaches the extension instead of the cache.
        let(:child_files) do
          ["directory/owner/some_directory_file.ts", "directory/owner/(my_folder)/some_other_file.ts", "app/madeup/other.rb"]
        end
        # Not in either batch, so these lookups reach the extension instead of the cache.
        let(:boot_file_without_codeowners) { "packs/my_other_package/my_file.rb" }
        let(:child_file_without_codeowners) { "frontend/javascripts/packages/my_other_package/my_file.jsx" }

        before do
          skip "fork is unavailable on this platform" unless Process.respond_to?(:fork)

          create_non_empty_application
          RustCodeOwners.generate_and_validate(nil, false)
          # A preloading server looks files up while it boots, before it forks.
          CodeOwnership.teams_for_files_from_codeowners(boot_files)
          CodeOwnership.for_file(boot_file_without_codeowners, from_codeowners: false)
        end

        it "looks up several files from CODEOWNERS" do
          teams = in_forked_child do
            CodeOwnership.teams_for_files_from_codeowners(child_files).transform_values { |team| team&.name }
          end

          expect(teams).to eq(
            "directory/owner/some_directory_file.ts" => "Bar",
            "directory/owner/(my_folder)/some_other_file.ts" => "Foo",
            "app/madeup/other.rb" => nil
          )
        end

        it "looks up a file without CODEOWNERS" do
          team = in_forked_child { CodeOwnership.for_file(child_file_without_codeowners, from_codeowners: false)&.name }

          expect(team).to eq("Bar")
        end

        # With the setting off the child starts the pool by design, so there is nothing to assert.
        if setting
          it "looks files up without starting the extension's threads" do
            added_threads = in_forked_child do
              allow(RustCodeOwners).to receive(:teams_for_files_on_calling_thread).and_call_original
              allow(RustCodeOwners).to receive(:for_file_on_calling_thread).and_call_original
              threads_before = native_thread_count
              CodeOwnership.teams_for_files_from_codeowners(child_files)
              CodeOwnership.for_file(child_file_without_codeowners, from_codeowners: false)
              added = native_thread_count - threads_before
              expect(RustCodeOwners).to have_received(:teams_for_files_on_calling_thread)
              expect(RustCodeOwners).to have_received(:for_file_on_calling_thread)
              added
            end

            expect(added_threads).to eq(0)
          end
        end
      end
    end
  end
end
