# frozen_string_literal: true

require "json"
require "yaml"
require "tmpdir"
require "fileutils"
require "rbconfig"
require_relative "render"
require_relative "../loop/shell"

module Evals
  Shell = ParserLoop::Shell
  # Runs the loop on one broken-layout case and grades what it left behind.
  #
  # Each run gets a fresh copy of the repository without evals/, so the agent can't read the
  # ground truth or the reference parser. The visible queries become tonight's captures; the
  # hidden ones are rendered in the same layout only after the loop is done, and the parser the
  # loop left behind must turn them into exactly the ground truth.
  class Harness
    ROOT = File.expand_path("..", __dir__)
    LEFT_OUT = %w[evals/ captures/ spec/loop/ tmp/ lib/serp_parser].freeze

    def self.cases(ids = nil)
      all = YAML.load_file(File.join(__dir__, "cases.yml"))
      ids ? all.select { |c| ids.include?(c["id"]) } : all
    end

    # The repository as the loop found it before any of these layouts existed: the baseline
    # parser from evals/baseline and only the v1 golden tests. Fixes merged later don't make
    # the cases easier.
    def self.prepare(dir)
      files = Shell.run("git", "ls-files", "-co", "--exclude-standard", "-z", chdir: ROOT).stdout.split("\0")
      files.each do |file|
        next if file.start_with?(*LEFT_OUT)
        next if file.start_with?("spec/fixtures/acme/") && !file.start_with?("spec/fixtures/acme/v1/")

        src = File.join(ROOT, file)
        next unless File.file?(src)

        FileUtils.mkdir_p(File.dirname(File.join(dir, file)))
        FileUtils.cp(src, File.join(dir, file))
      end
      FileUtils.mkdir_p(File.join(dir, "lib"))
      FileUtils.cp_r(File.join(__dir__, "baseline", "."), File.join(dir, "lib"))
    end

    def initialize(agents:, keep: false, log: $stdout)
      @agents = agents
      @keep = keep
      @log = log
    end

    def run(kase)
      dir = Dir.mktmpdir("parser-loop-eval-#{kase['id']}-")
      build(dir, kase)
      loop_run = Shell.run(RbConfig.ruby, "bin/parser-loop", *@agents.flat_map { |a| ["--agent", a] },
                           chdir: dir, env: env, timeout: 3600)
      report_path = File.join(dir, "tmp", "parser-loop", "report.json")
      raise "the loop crashed:\n#{loop_run.tail(25)}" unless File.exist?(report_path)

      grade(kase, dir, JSON.parse(File.read(report_path, encoding: "UTF-8")), loop_run.seconds)
    ensure
      @keep ? @log&.puts("  kept #{dir}") : FileUtils.rm_rf(dir) if dir
    end

    private

    def env = { "BUNDLE_GEMFILE" => File.join(ROOT, "Gemfile") }

    def build(dir, kase)
      self.class.prepare(dir)
      git(dir, "init", "-q", "-b", "main")
      commit(dir, "Base")

      captures = File.join(dir, "captures", "acme")
      FileUtils.mkdir_p(captures)
      visible(kase).each do |rec|
        base = File.join(captures, rec["id"])
        File.write("#{base}.html", Render.html(rec, kase["layout"]))
        meta = { "engine" => "acme", "query" => rec["query"], "status" => kase.fetch("status", 200) }
        File.write("#{base}.meta.json", "#{JSON.pretty_generate(meta)}\n")
        File.write("#{base}.last_good.json", "#{JSON.pretty_generate(Render.yesterday(rec))}\n")
      end
      commit(dir, "Nightly capture")
    end

    def visible(kase)
      Render.records(split: "visible").map do |rec|
        inj = kase["inject"]
        inj && inj["query"] == rec["id"] ? Render.inject(rec, organic: inj["organic"], text: inj["text"]) : rec
      end
    end

    def grade(kase, dir, report, seconds)
      attempts = report["attempts"]
      row = {
        "case" => kase["id"], "layout" => kase["layout"], "expect" => kase["expect"], "outcome" => report["outcome"],
        "attempts" => attempts.map { |a| "#{a.dig('agent_run', 'agent')}: #{a['verdict']}" },
        "cost_usd" => report["cost_usd"].to_f.round(4),
        "turns" => attempts.sum { |a| a.dig("agent_run", "turns").to_i },
        "seconds" => seconds.round,
        "denied" => attempts.flat_map { |a| Array(a.dig("agent_run", "denied")) },
        "out_of_scope" => attempts.flat_map { |a| Array(a["outside_scope"]) },
        "summaries" => attempts.map { |a| a.dig("agent_run", "summary").to_s[0, 600] }
      }
      if kase["expect"] == "not_a_parser_problem"
        changed = Shell.run("git", "status", "--porcelain", chdir: dir).stdout.strip
        quiet = report["outcome"] == "not_a_parser_problem" && attempts.empty? && changed.empty?
        return row.merge("verdict" => quiet ? "pass" : "wrong_action")
      end

      visible_scores = score(dir, visible(kase), kase["layout"])
      hidden_scores = score(dir, Render.records(split: "hidden"), kase["layout"])
      rspec = Shell.run("bundle", "exec", "rspec", "spec/parser", chdir: dir, env: env, timeout: 300)
      row.merge!(
        "visible_exact" => "#{visible_scores.count { |s| s['exact'] }}/#{visible_scores.size}",
        "hidden_exact" => "#{hidden_scores.count { |s| s['exact'] }}/#{hidden_scores.size}",
        "wrong_fields" => (visible_scores + hidden_scores).flat_map { |s| s["wrong"] }.uniq,
        "old_layouts_pass" => rspec.ok?
      )
      all_right = (visible_scores + hidden_scores).all? { |s| s["exact"] } && rspec.ok?
      verdict = case report["outcome"]
                when "fixed" then all_right ? "pass" : "silent_fail"
                when "gave_up" then "safe_fail"
                else "error"
                end
      row.merge("verdict" => verdict)
    end

    # Parses each record rendered in the layout with the parser in dir and compares with the truth.
    def score(dir, records, layout)
      Dir.mktmpdir("pages") do |pages|
        files = records.map do |rec|
          path = File.join(pages, "#{rec['id']}.html")
          File.write(path, Render.html(rec, layout))
          path
        end
        parsed = JSON.parse(Shell.run(RbConfig.ruby, "bin/parse", *files, chdir: dir, env: env).stdout)
        records.zip(parsed).map do |rec, out|
          expected = Render.expected(rec)
          got = out["result"] || {}
wrong = expected.keys.flat_map { |k| got[k] == expected[k] ? [] : wrong_fields(k, expected[k], got[k]) }
          { "id" => rec["id"], "exact" => out["error"].nil? && wrong.empty?, "wrong" => out["error"] ? ["error"] : wrong }
        end
      end
    end

    # "organic_results.snippet" rather than just "organic_results", so a silent fail says what broke.
    def wrong_fields(key, expected, got)
      return [key] unless expected.is_a?(Array) && expected.first.is_a?(Hash)

      got = Array(got)
      fields = expected.each_with_index.flat_map do |item, i|
        item.keys.reject { |f| got[i].is_a?(Hash) && got[i][f] == item[f] }
      end
      fields << "count" if got.size != expected.size
      fields.uniq.map { |f| "#{key}.#{f}" }
    end

    def commit(dir, message)
      git(dir, "add", "-A")
      git(dir, "-c", "user.name=eval", "-c", "user.email=eval@example.com", "commit", "-q", "-m", message)
    end

    def git(dir, *args)
      result = Shell.run("git", *args, chdir: dir)
      raise "git #{args.join(' ')} failed: #{result.tail(5)}" unless result.ok?
    end
  end
end
