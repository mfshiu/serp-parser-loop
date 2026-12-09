# frozen_string_literal: true

require "json"
require "fileutils"

module ParserLoop
  # Turns a run into the JSON log, the job summary, and the text of the pull request or issue.
  module Report
    module_function

    def write(report, dir)
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "report.json"), "#{JSON.pretty_generate(report)}\n")
      markdown = summary(report)
      File.write(File.join(dir, "report.md"), markdown)
      File.write(ENV["GITHUB_STEP_SUMMARY"], markdown, mode: "a") if ENV["GITHUB_STEP_SUMMARY"]
    end

    def summary(report)
      lines = ["## Parser loop: #{report['outcome']}", ""]
      lines += captures_table(report["before"]) if report["before"]
      lines += ["", *attempts_table(report)] unless report["attempts"].empty?
      lines << "" << "Pull request: #{report['pull_request']}" if report["pull_request"]
      lines << "" << "Issue: #{report['issue']}" if report["issue"]
      "#{lines.join("\n")}\n"
    end

    def pr_title(report)
      ids = report["before"]["pages"].select { |p| p["status"] == "parser_broken" }.map { |p| p["id"] }
      "Fix Acme parser for new result markup (#{ids.size} #{ids.size == 1 ? 'capture' : 'captures'})"
    end

    def commit_message(report, attempt)
      run = attempt["agent_run"]
      <<~MSG
        #{pr_title(report)}

        Opened by the parser loop after bin/check flagged tonight's captures.
        Agent: #{run['agent']}, #{run['turns']} turns, $#{format('%.2f', run['cost_usd'].to_f)}.
        Verified by the loop: scope, bundle exec rspec spec/parser, bin/check on every capture.
      MSG
    end

    def pr_body(report, attempt)
      run = attempt["agent_run"]
      after_ok = attempt["after"]["pages"].count { |p| p["status"] == "ok" }
      <<~MD
        The nightly check found captures that no longer parse. This draft was written by an agent and checked by the loop; a person merges it.

        ### What broke
        #{captures_table(report['before']).join("\n")}

        ### What the agent changed
        #{run['agent']}: #{run['turns']} turns, $#{format('%.2f', run['cost_usd'].to_f)}, #{run['seconds']} s.

        #{quote(run['summary'])}

        ```
        #{report['diffstat'].to_s.strip}
        ```

        ### How the loop verified it
        - [x] Only `lib/serp_parser/` changed
        - [x] `bundle exec rspec spec/parser`: #{report['rspec']} (every older layout still parses to its golden JSON)
        - [x] `bin/check`: #{after_ok} of #{attempt['after']['pages'].size} captures pass every check, including overlap with the last good parse
        - [ ] **Needs a person:** the expected JSON for the new fixtures (#{report['fixtures'].map { |f| "`#{f}`" }.join(', ')}) was written by the fixed parser. Compare at least one with the page before merging.

        ### Attempts
        #{attempts_table(report).join("\n")}

        <sub>Kill switch: set the repository variable `PARSER_LOOP_ENABLED` to `false`, or commit `loop/DISABLED`.</sub>
      MD
    end

    def issue_body(report)
      <<~MD
        Every agent attempt failed, so nothing was changed. The captures still don't parse.

        ### What broke
        #{captures_table(report['before']).join("\n")}

        ### Attempts
        #{attempts_table(report).join("\n")}

        #{report['attempts'].map { |a| "**#{a.dig('agent_run', 'agent')}** (#{a['verdict']}): #{a['why']}" }.join("\n\n")}
      MD
    end

    def captures_table(check)
      rows = check["pages"].map do |p|
        codes = p["violations"].map { |v| v["code"] }.tally.map { |code, n| n > 1 ? "#{code} ×#{n}" : code }
        detail = [p["error"], *codes].compact.first(4).join(", ")
        "| `#{p['file']}` | #{p['status']} | #{p['counts']['organic']} | #{p['counts']['ads']} | #{detail} |"
      end
      ["| Capture | Status | Organic | Ads | Problems |", "|---|---|---|---|---|", *rows]
    end

    def attempts_table(report)
      rows = report["attempts"].each_with_index.map do |a, i|
        run = a["agent_run"]
        "| #{i + 1} | #{run['agent']} | #{a['verdict']} | #{run['turns']} | $#{format('%.2f', run['cost_usd'].to_f)} | #{run['seconds']} s |"
      end
      ["| # | Agent | Verdict | Turns | Cost | Time |", "|---|---|---|---|---|---|", *rows]
    end

    def quote(text)
      return "> (no summary)" if text.to_s.strip.empty?

      text.strip.lines.map { |l| "> #{l.rstrip}" }.join("\n")
    end
  end
end
