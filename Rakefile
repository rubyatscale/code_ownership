# frozen_string_literal: true

GEMSPEC = Gem::Specification.load("code_ownership.gemspec")

task build: "pkg:ruby"

desc "Run the extension's Rust tests"
task :cargo_test do
  sh "cargo", "test", "--manifest-path", "ext/code_ownership/Cargo.toml"
end

task default: %w(env:dev compile spec cargo_test)
