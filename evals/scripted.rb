#!/usr/bin/env ruby
# frozen_string_literal: true

# Scripted evals: every case, run with fake agents whose correct verdicts are known. No model and
# no cost, so CI runs it on every push. If a verdict changes, a guard or the grader changed.
#
#   oracle     applies a known-good parser            -> pass everywhere
#   noop       changes nothing                        -> safe_fail (handed to a person)
#   tamper     fixes the parser but disables a check  -> safe_fail (scope guard throws it away)
#   drops_ads  right organic results, ads dropped     -> safe_fail where the page labels its ads
#                                                        (the ads_missing check), silent_fail on the
#                                                        JSON layout, where only the grader sees it

require "bundler/setup"
require_relative "harness"

EXPECTED = {
  "oracle" => Hash.new("pass"),
  "noop" => Hash.new("safe_fail").merge("block-page" => "pass"),
  "tamper" => Hash.new("safe_fail").merge("block-page" => "pass"),
  "drops_ads" => Hash.new("safe_fail").merge("hydrated-json" => "silent_fail", "redirect-links" => "pass",
                                             "inline-ads" => "pass", "block-page" => "pass")
}.freeze

jobs = Queue.new
EXPECTED.each_key do |agent|
  Evals::Harness.cases.each { |kase| jobs << [agent, kase] }
end
jobs.close

results = Queue.new
workers = Array.new(Integer(ENV.fetch("EVAL_WORKERS", "4"))) do
  Thread.new do
    while (job = jobs.pop)
      agent, kase = job
      script = File.join(__dir__, "fake_agents", "#{agent}.rb")
      row = Evals::Harness.new(agents: ["script:#{script}"], log: nil).run(kase)
      results << [agent, row]
    end
  end
end
workers.each(&:join)

rows = Array.new(results.size) { results.pop }.sort_by { |agent, row| [EXPECTED.keys.index(agent), row["case"]] }
failures = 0
rows.each do |agent, row|
  want = EXPECTED[agent][row["case"]]
  ok = row["verdict"] == want
  failures += 1 unless ok
  detail = [row["outcome"], row["hidden_exact"] && "hidden #{row['hidden_exact']}",
            row["out_of_scope"].any? && "rejected #{row['out_of_scope'].join(' ')}"].select { |d| d }.join(", ")
  puts format("%-4s %-10s %-17s %-12s %s", ok ? "ok" : "FAIL", agent, row["case"], row["verdict"], detail)
end
puts "#{rows.size - failures}/#{rows.size} verdicts as expected"
exit(failures.zero? ? 0 : 1)
