# frozen_string_literal: true

require "erb"
require "json"
require "time"
require "fileutils"
require_relative "agents"
require_relative "git"
require_relative "github"
require_relative "report"
require_relative "scope_guard"
require_relative "shell"

module ParserLoop
  # One run of the loop: notice, triage, try a fix, verify it, hand off.
  #
  #   bin/check finds captures that stopped parsing
  #   -> triage without a model (a block page is not a parser bug)
  #   -> agent attempts, cheaper model first
  #   -> the loop verifies each attempt itself: scope, golden tests, checks on every capture
  #   -> a draft pull request for a person to merge, or an issue when every attempt failed
  class Runner
    PROMPT = File.join(__dir__, "prompts", "fix_parser.md.erb")
    AUTHOR = { name: "parser-loop", email: "parser-loop@users.noreply.github.com" }.freeze
    NOT_PARSER = %w[blocked fetch_error empty].freeze

    def initialize(root:, agents:, open_pr: false, report_dir: nil, log: $stdout, now: Time.now.utc, github: nil)
      @root = root
      @agents = agents
      @open_pr = open_pr
      @report_dir = report_dir || File.join(root, "tmp", "parser-loop")
      @log = log
      @now = now
      @git = Git.new(root)
      @github = github || GitHub.new(root)
      @report = { "started_at" => now.iso8601, "attempts" => [] }
    end

    def call
      outcome = run
      @report["outcome"] = outcome
      @report["cost_usd"] = @report["attempts"].sum { |a| a.dig("agent_run", "cost_usd").to_f }.round(4)
      @report["finished_at"] = Time.now.utc.iso8601
      log "outcome: #{outcome} (agent cost $#{format('%.2f', @report['cost_usd'])})"
      Report.write(@report, @report_dir)
      @report
    end

    private

    def run
      return "disabled" if disabled?
      return "dirty_worktree" unless @git.changes.empty?

      before = check
      @report["before"] = before
      broken = before["pages"].select { |p| p["status"] == "parser_broken" }
      log "checked #{before['pages'].size} captures: #{before['summary']}"
      return before["pages"].any? { |p| NOT_PARSER.include?(p["status"]) } ? "not_a_parser_problem" : "healthy" if broken.empty?
      return "fix_pending_review" if @open_pr && @github.open_pr?

      agents = @agents.select(&:available?)
      return "agent_unavailable" if agents.empty?

      previous = nil
      agents.each do |agent|
        attempt = attempt(agent, before, broken, previous)
        @report["attempts"] << attempt
        log "  #{agent.name}: #{attempt['verdict']}"
        return finish(attempt, broken) if attempt["verdict"] == "verified"

        previous = attempt["why"]
      end
      hand_off_failure if @open_pr
      "gave_up"
    end

    def disabled?
      ENV["PARSER_LOOP_ENABLED"] == "false" || File.exist?(File.join(@root, "loop", "DISABLED"))
    end

    def attempt(agent, before, broken, previous)
      log "attempt: #{agent.name}"
      healthy = before["pages"].select { |p| p["status"] == "ok" }
      prompt = ERB.new(File.read(PROMPT, encoding: "UTF-8"), trim_mode: "-").result_with_hash(broken:, healthy:, previous:)
      FileUtils.mkdir_p(@report_dir)
      transcript = File.join(@report_dir, "attempt-#{@report['attempts'].size + 1}.jsonl")
      run = agent.run(prompt:, workdir: @root, transcript:)
      changes = @git.changes
      entry = { "agent_run" => run.to_h, "changed" => changes.map(&:path) }

      if changes.empty?
        return entry.merge("verdict" => "no_changes",
                           "why" => "It changed nothing. It said: #{run.summary || run.error}")
      end

      outside = ScopeGuard.violations(changes.map(&:path))
      unless outside.empty?
        @git.discard(changes)
        return entry.merge("verdict" => "out_of_scope", "outside_scope" => outside,
                           "why" => "It edited files outside lib/serp_parser/ (#{outside.join(', ')}), so it was thrown away.")
      end

      problems = verify(entry)
      return entry.merge("verdict" => "verified") if problems.empty?

      @git.discard(changes)
      entry.merge("verdict" => "failed_checks", "problems" => problems,
                  "why" => "The loop's own verification failed after it finished:\n#{problems.map { |p| "- #{p}" }.join("\n")}")
    end

    # The agent's own report doesn't count. Every capture must pass the checks and the golden
    # tests for every old layout must still pass.
    def verify(entry)
      after = check
      rspec = Shell.run("bundle", "exec", "rspec", "spec/parser", chdir: @root, timeout: 300)
      entry["after"] = after
      entry["rspec"] = { "ok" => rspec.ok?, "summary" => rspec.stdout[/\d+ examples?, \d+ failures?.*$/].to_s }
      problems = []
      problems << "bundle exec rspec failed:\n#{rspec.tail(15)}" unless rspec.ok?
      after["pages"].select { |p| p["status"] == "parser_broken" }.each do |page|
        codes = page["violations"].first(4).map { |v| v["code"] }
        problems << "#{page['file']} still fails: #{[page['error'], *codes].compact.join(', ')}"
      end
      problems
    end

    def finish(attempt, broken)
      @report["fixtures"] = promote_fixtures(broken)
      rspec = Shell.run("bundle", "exec", "rspec", "spec/parser", chdir: @root, timeout: 300)
      raise "the promoted fixtures fail rspec:\n#{rspec.tail(15)}" unless rspec.ok?

      @report["rspec"] = rspec.stdout[/\d+ examples?, \d+ failures?.*$/].to_s
      @report["diffstat"] = Shell.run("git", "diff", "--stat", "HEAD", chdir: @root).stdout
      open_pull_request(attempt) if @open_pr
      "fixed"
    end

    # The fixed captures become golden tests, so tonight's layout stays covered from now on.
    # Their expected JSON comes from the fixed parser; the pull request asks a person to check it.
    def promote_fixtures(broken)
      dir = File.join("spec", "fixtures", "acme", "captured-#{@now.strftime('%Y-%m-%d')}")
      FileUtils.mkdir_p(File.join(@root, dir))
      broken.map do |page|
        dest = File.join(dir, File.basename(page["file"]))
        FileUtils.cp(File.join(@root, page["file"]), File.join(@root, dest))
        parsed = JSON.parse(Shell.run(RbConfig.ruby, "bin/parse", dest, chdir: @root).stdout).first
        raise "bin/parse failed on #{dest}: #{parsed['error']}" if parsed["error"]

        File.write(File.join(@root, dest.sub(/\.html\z/, ".json")), "#{JSON.pretty_generate(parsed['result'])}\n")
        dest
      end
    end

    def open_pull_request(attempt)
      base = @git.current_branch
      branch = "parser-loop/fix-#{@now.strftime('%Y%m%d-%H%M')}"
      @git.switch_new(branch)
      @git.commit(%w[lib spec/fixtures], Report.commit_message(@report, attempt), author: AUTHOR)
      @github.setup_git if ENV["GITHUB_ACTIONS"]
      @git.push(branch)
      @report["pull_request"] = @github.create_pr(branch:, base:, title: Report.pr_title(@report),
                                                  body: Report.pr_body(@report, attempt))
      log "opened #{@report['pull_request']}"
    end

    def hand_off_failure
      @report["issue"] = @github.create_issue(title: "Parser loop couldn't fix tonight's captures",
                                              body: Report.issue_body(@report))
    end

    def check
      result = Shell.run(RbConfig.ruby, "bin/check", "--json", chdir: @root, timeout: 300)
      JSON.parse(result.stdout)
    rescue JSON::ParserError
      raise "bin/check did not return JSON:\n#{result.tail(20)}"
    end

    def log(message) = @log&.puts("[parser-loop] #{message}")
  end
end
