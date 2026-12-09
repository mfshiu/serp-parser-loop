# frozen_string_literal: true

require "json"
require "tmpdir"
require "fileutils"
require_relative "shell"

module ParserLoop
  AgentRun = Data.define(:agent, :ok, :summary, :cost_usd, :turns, :seconds, :tools, :denied, :transcript, :error) do
    def to_h = super.transform_keys(&:to_s)
  end

  # Claude Code in headless mode, with only the tools this job needs.
  #
  # Edits are limited to lib/serp_parser/ and the shell to the two commands that check the work.
  # No web access, no MCP servers, hooks, plugins or CLAUDE.md (--safe-mode), no saved session, and
  # the evals (which hold the answers) are unreadable. The process gets a scrubbed environment and an
  # empty config directory, so it never sees the GitHub token the loop uses afterwards to open the
  # pull request, or anyone's Claude login. Every tool call is kept in a transcript.
  class ClaudeCodeAgent
    TOOLS = %w[Read Grep Glob Edit Write Bash].freeze
    ALLOWED = [
      "Read", "Grep", "Glob",
      "Edit(lib/serp_parser/**)", "Write(lib/serp_parser/**)",
      "Bash(bundle exec rspec:*)", "Bash(bin/check:*)", "Bash(ruby bin/check:*)"
    ].freeze
    DENIED = ["Read(evals/**)", "Edit(evals/**)"].freeze
    SECRET_ENV = /TOKEN|SECRET|PASSWORD|API_KEY|CREDENTIAL|\A(CLAUDE|ANTHROPIC|GH_|GITHUB_TOKEN)/i

    attr_reader :model

    def initialize(model:, max_turns: 40, max_budget_usd: 3.0, timeout: 1200, bin: ENV.fetch("CLAUDE_BIN", "claude"))
      @model = model
      @max_turns = max_turns
      @max_budget_usd = max_budget_usd
      @timeout = timeout
      @bin = bin
    end

    def name = "claude-code/#{@model}"

    def available? = !credentials.empty?

    def run(prompt:, workdir:, transcript: nil)
      Dir.mktmpdir("claude-config") do |config_dir|
        result = Shell.run(*command, chdir: workdir, env: environment(config_dir), stdin: prompt, timeout: @timeout)
        File.write(transcript, result.stdout) if transcript
        parse(result, transcript)
      end
    end

    def command
      cmd = [@bin, "-p", "--output-format", "stream-json", "--verbose", "--model", @model,
             "--max-turns", @max_turns.to_s, "--max-budget-usd", @max_budget_usd.to_s,
             "--permission-mode", "dontAsk", "--safe-mode", "--no-session-persistence", "--strict-mcp-config"]
      # Not --bare: its minimal mode keeps only Bash, Read and Edit, and without Grep and Glob the
      # agent reaches for shell commands the allow list refuses.
      cmd + ["--tools", *TOOLS, "--disallowedTools", *DENIED, "--allowedTools", *ALLOWED]
    end

    private

    # An API key is metered per token. A subscription token is cheaper on a plan with headroom,
    # within the plan's terms.
    def credentials
      return { "ANTHROPIC_API_KEY" => ENV["ANTHROPIC_API_KEY"] } unless ENV["ANTHROPIC_API_KEY"].to_s.empty?
      return { "CLAUDE_CODE_OAUTH_TOKEN" => ENV["CLAUDE_CODE_OAUTH_TOKEN"] } unless ENV["CLAUDE_CODE_OAUTH_TOKEN"].to_s.empty?

      {}
    end

    def environment(config_dir)
      scrubbed = ENV.keys.grep(SECRET_ENV).to_h { |key| [key, nil] }
      scrubbed.merge(credentials, "CLAUDE_CONFIG_DIR" => config_dir)
    end

    def parse(result, transcript)
      events = result.stdout.lines.filter_map do |line|
        JSON.parse(line)
      rescue JSON::ParserError
        nil
      end
      final = events.reverse.find { |e| e["type"] == "result" }
      tools = events.select { |e| e["type"] == "assistant" }
                    .flat_map { |e| Array(e.dig("message", "content")) }
                    .select { |c| c["type"] == "tool_use" }.map { |c| c["name"] }.tally
      unless final
        return AgentRun.new(agent: name, ok: false, summary: nil, cost_usd: nil, turns: nil, seconds: result.seconds,
                            tools:, denied: [], transcript:, error: "no result from claude: #{result.tail(8).strip}")
      end

      denied = Array(final["permission_denials"]).map do |d|
        "#{d['tool_name']} #{JSON.generate(d['tool_input'] || {})[0, 160]}"
      end
      AgentRun.new(
        agent: name, ok: final["subtype"] == "success" && !final["is_error"], summary: final["result"],
        cost_usd: final["total_cost_usd"]&.round(4), turns: final["num_turns"], seconds: result.seconds,
        tools:, denied:, transcript:, error: final["subtype"] == "success" ? nil : final["subtype"]
      )
    end
  end

  # Runs a local script as the "agent". Used by the scripted evals and the tests:
  # one that cheats, one that does nothing, one that applies a known-good fix.
  class CommandAgent
    def initialize(script)
      @script = File.expand_path(script)
    end

    def name = "script/#{File.basename(@script, '.rb')}"

    def available? = File.exist?(@script)

    def run(prompt:, workdir:, transcript: nil)
      result = Shell.run(RbConfig.ruby, @script, chdir: workdir, stdin: prompt, timeout: 120)
      File.write(transcript, result.stdout) if transcript
      AgentRun.new(agent: name, ok: result.ok?, summary: result.stdout.strip, cost_usd: 0.0, turns: 0,
                   seconds: result.seconds, tools: {}, denied: [], transcript:,
                   error: result.ok? ? nil : result.tail(5))
    end
  end
end
