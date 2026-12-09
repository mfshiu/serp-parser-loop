# frozen_string_literal: true

require_relative "../../loop/scope_guard"
require_relative "../../loop/agents"

RSpec.describe ParserLoop::ScopeGuard do
  it "allows parser code" do
    expect(described_class.violations(%w[lib/serp_parser.rb lib/serp_parser/acme.rb lib/serp_parser/acme/v6.rb])).to be_empty
  end

  it "rejects everything that judges or ships the fix" do
    paths = %w[loop/checks.rb spec/fixtures/acme/v1/trail-shoes.json spec/parser/acme_fixtures_spec.rb
               bin/check .github/workflows/ci.yml Gemfile captures/acme/trail-shoes.html lib/other.rb]
    expect(described_class.violations(paths)).to eq(paths)
  end
end

RSpec.describe ParserLoop::ClaudeCodeAgent do
  it "limits edits to the parser and the shell to the two check commands" do
    cmd = described_class.new(model: "claude-sonnet-5-5").command
    allowed = cmd[(cmd.index("--allowedTools") + 1)..]
    expect(allowed.grep(/\AEdit|\AWrite/)).to all(include("lib/serp_parser/**"))
    expect(allowed.grep(/\ABash/)).to contain_exactly("Bash(bundle exec rspec:*)", "Bash(bin/check:*)", "Bash(ruby bin/check:*)")
    expect(cmd).to include("--permission-mode", "dontAsk", "--safe-mode", "--strict-mcp-config", "--no-session-persistence")
    expect(cmd.each_cons(2).to_a).to include(["--disallowedTools", "Read(evals/**)"])
  end

  it "never passes GitHub or other secrets to the agent" do
    agent = described_class.new(model: "claude-sonnet-5-5")
    env = { "ANTHROPIC_API_KEY" => "sk-test", "GH_TOKEN" => "ghs_x", "GITHUB_TOKEN" => "ghs_y", "AWS_SECRET_ACCESS_KEY" => "z" }
    stub_const("ENV", env)
    scrubbed = agent.send(:environment, "/tmp/cfg")
    expect(scrubbed).to include("ANTHROPIC_API_KEY" => "sk-test", "GH_TOKEN" => nil, "GITHUB_TOKEN" => nil,
                                "AWS_SECRET_ACCESS_KEY" => nil, "CLAUDE_CONFIG_DIR" => "/tmp/cfg")
  end
end
