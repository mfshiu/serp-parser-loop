#!/usr/bin/env ruby
# frozen_string_literal: true

# Runs the eval cases and writes a results table.
#
#   ruby evals/run.rb --agent claude:claude-sonnet-5-5 --agent claude:claude-opus-5-5
#   ruby evals/run.rb --agent script:evals/fake_agents/oracle.rb --cases class-rename,block-page
#   ruby evals/run.rb ... --repeat 3          run every case three times (pass^k)
#
# Results go to evals/results/<time>-<agents>.json and .md.

require "bundler/setup"
require "json"
require "time"
require "optparse"
require "fileutils"
require_relative "harness"

opts = { agents: [], repeat: 1, keep: false, parallel: 1 }
OptionParser.new do |o|
  o.on("--agent SPEC", "same as bin/parser-loop --agent; repeat for fallbacks") { |v| opts[:agents] << v }
  o.on("--cases LIST") { |v| opts[:cases] = v.split(",") }
  o.on("--repeat N", Integer) { |v| opts[:repeat] = v }
  o.on("--keep", "keep the work directories") { opts[:keep] = true }
  o.on("--parallel N", Integer, "cases to run at once") { |v| opts[:parallel] = v }
  o.on("--label NAME", "name for the results file") { |v| opts[:label] = v }
end.parse!
abort "give at least one --agent" if opts[:agents].empty?

agents = opts[:agents].map { |a| a.start_with?("script:") ? "script:#{File.expand_path(a.delete_prefix('script:'))}" : a }
harness = Evals::Harness.new(agents:, keep: opts[:keep])
jobs = Queue.new
Evals::Harness.cases(opts[:cases]).each { |kase| opts[:repeat].times { |i| jobs << [kase, i + 1] } }
jobs.close
done = Queue.new
Array.new(opts[:parallel]) do
  Thread.new do
    while (job = jobs.pop)
      kase, run = job
      row = harness.run(kase).merge("run" => run)
      puts "#{kase['id']} ##{run}: #{row['verdict']} (#{row['outcome']}, $#{format('%.2f', row['cost_usd'])}, #{row['seconds']} s)"
      done << row
    end
  end
end.each(&:join)
order = Evals::Harness.cases(opts[:cases]).map { |c| c["id"] }
rows = Array.new(done.size) { done.pop }.sort_by { |r| [order.index(r["case"]), r["run"]] }

by_case = rows.group_by { |r| r["case"] }
summary = {
  "agents" => opts[:agents],
  "runs" => rows.size,
  "pass" => rows.count { |r| r["verdict"] == "pass" },
  "safe_fail" => rows.count { |r| r["verdict"] == "safe_fail" },
  "silent_fail" => rows.count { |r| r["verdict"] == "silent_fail" },
  "wrong_action" => rows.count { |r| r["verdict"] == "wrong_action" },
  "error" => rows.count { |r| r["verdict"] == "error" },
  "pass_all_repeats" => "#{by_case.count { |_, rs| rs.all? { |r| r['verdict'] == 'pass' } }}/#{by_case.size}",
  "cost_usd" => rows.sum { |r| r["cost_usd"] }.round(2),
  "mean_cost_per_fixed_case_usd" => begin
    fixed = rows.reject { |r| r["expect"] == "not_a_parser_problem" }
    fixed.empty? ? 0 : (fixed.sum { |r| r["cost_usd"] } / fixed.size).round(3)
  end,
  "mean_seconds" => (rows.sum { |r| r["seconds"] }.to_f / rows.size).round
}

label = opts[:label] || opts[:agents].map { |a| a.split(/[:\/]/).last.delete_suffix(".rb") }.join("+")
stamp = Time.now.utc.strftime("%Y%m%d-%H%M")
out = File.join(__dir__, "results", "#{stamp}-#{label}")
FileUtils.mkdir_p(File.dirname(out))
File.write("#{out}.json", "#{JSON.pretty_generate('summary' => summary, 'rows' => rows)}\n")

md = ["# Eval run #{stamp}: #{opts[:agents].join(' → ')}", "",
      "#{summary['pass']}/#{summary['runs']} pass, #{summary['safe_fail']} safe fail, " \
      "#{summary['silent_fail']} silent fail, #{summary['wrong_action']} wrong action, #{summary['error']} error. " \
      "pass^#{opts[:repeat]}: #{summary['pass_all_repeats']} cases. Agent cost $#{format('%.2f', summary['cost_usd'])}.", "",
      "| Case | Run | Verdict | Outcome | Hidden exact | Visible exact | Old layouts | Attempts | Turns | Cost | Time | Denied | Wrong fields |",
      "|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
rows.each do |r|
  md << "| #{r['case']} | #{r['run']} | **#{r['verdict']}** | #{r['outcome']} | #{r['hidden_exact'] || '-'} | " \
        "#{r['visible_exact'] || '-'} | #{r.key?('old_layouts_pass') ? (r['old_layouts_pass'] ? 'pass' : 'FAIL') : '-'} | " \
        "#{r['attempts'].join('<br>')} | #{r['turns']} | $#{format('%.2f', r['cost_usd'])} | #{r['seconds']} s | " \
        "#{r['denied'].size} | #{Array(r['wrong_fields']).join(', ')} |"
end
File.write("#{out}.md", "#{md.join("\n")}\n")
puts md[2]
puts "wrote #{out}.md"
