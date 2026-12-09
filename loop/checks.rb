# frozen_string_literal: true

require "nokogiri"
require "uri"

module ParserLoop
  # Judges a parsed page without knowing the right answer. These catch the failures that don't raise:
  # an empty result list, tracking URLs where the result URL should be, ads counted as organic results.
  #
  # The agent can't change this file. The scope guard throws away any attempt that touches it,
  # because the thing being graded must not be able to edit its own grader.
  module Checks
    MIN_ORGANIC = 3
    MIN_SNIPPET_SHARE = 0.7
    MIN_OVERLAP = 0.5
    ENGINE_HOSTS = %w[acme.example www.acme.example ads.acme.example].freeze
AD_LABEL = /\A(ad|ads|sponsored)\z/i
TEXT_FIELDS = %w[title displayed_link date snippet].freeze
LEFTOVER = /\A[[:space:]·—–|•›»:;,-]|[[:space:]]\z/
MAX_FIELD_DRIFT = 0.4

    Violation = Data.define(:code, :detail) do
      def to_h = { "code" => code.to_s, "detail" => detail }
      def to_s = "#{code}: #{detail}"
    end

    module_function

    def run(result, last_good: nil, html: nil)
      return [violation(:not_a_hash, "parser returned #{result.class}")] unless result.is_a?(Hash)

      organic = Array(result["organic_results"])
      ads = Array(result["ads"])
      out = page_violations(result, organic)
organic.each_with_index { |item, i| out.concat(item_violations(item, i, "organic_results")) }
out.concat(leftover_violations(organic))
      ads.each_with_index { |item, i| out.concat(item_violations(item, i, "ads")) }
      out.concat(duplicate_violations(organic))
      out.concat(snippet_violations(organic))
out.concat(overlap_violations(organic, last_good)) if last_good
out.concat(drift_violations(organic, last_good)) if last_good
      out.concat(ad_label_violations(html, ads)) if html
      out
    end

    def page_violations(result, organic)
      out = []
      out << violation(:missing_query, "query is blank") if blank?(result["query"])
      total = result["total_results"]
      out << violation(:missing_total, "total_results is #{total.inspect}") unless total.is_a?(Integer) && total.positive?
      if organic.size < MIN_ORGANIC
        out << violation(:too_few_organic, "#{organic.size} organic results, expected at least #{MIN_ORGANIC}")
      end
      out
    end

    def item_violations(item, index, list)
      where = "#{list}[#{index}]"
      return [violation(:not_a_hash, where)] unless item.is_a?(Hash)

      out = []
      out << violation(:bad_position, "#{where}.position is #{item['position'].inspect}") unless item["position"] == index + 1
      out << violation(:missing_title, where) if blank?(item["title"])
      out << violation(:missing_displayed_link, where) if blank?(item["displayed_link"])
      out.concat(link_violations(item["link"], "#{where}.link"))
      Array(item["sitelinks"]).each_with_index do |s, j|
        out.concat(link_violations(s.is_a?(Hash) ? s["link"] : nil, "#{where}.sitelinks[#{j}].link"))
      end
      out
    end

    def link_violations(link, where)
      return [violation(:missing_link, where)] if blank?(link)

      uri = URI.parse(link)
      unless uri.is_a?(URI::HTTP) && uri.host
        return [violation(:bad_link, "#{where} is not an absolute http(s) URL: #{link}")]
      end
      if ENGINE_HOSTS.include?(uri.host)
        return [violation(:engine_link, "#{where} points at the engine (#{uri.host}), not at the result: #{link}")]
      end

      []
    rescue URI::InvalidURIError
      [violation(:bad_link, "#{where} does not parse as a URL: #{link}")]
    end

    def duplicate_violations(organic)
      dupes = organic.filter_map { |o| o["link"] if o.is_a?(Hash) }.tally.select { |_, n| n > 1 }.keys
      dupes.empty? ? [] : [violation(:duplicate_link, dupes.join(", "))]
    end

    def snippet_violations(organic)
      return [] if organic.size < MIN_ORGANIC

      share = organic.count { |o| o.is_a?(Hash) && !blank?(o["snippet"]) }.fdiv(organic.size)
      return [] if share >= MIN_SNIPPET_SHARE

      [violation(:few_snippets, format("only %<pct>d%% of organic results have a snippet", pct: share * 100))]
    end

    # Results for the same query change slowly. If most of the last good parse's links are gone,
    # the parser is probably reading the wrong part of the page.
    def overlap_violations(organic, last_good)
      before = Array(last_good["organic_results"]).filter_map { |o| o["link"] }
      now = organic.filter_map { |o| o["link"] if o.is_a?(Hash) }
      return [] if before.empty? || now.empty?

      share = (before & now).size.fdiv(before.size)
      return [] if share >= MIN_OVERLAP

      [violation(:low_overlap, format("only %<pct>d%% of the last good parse's links are still there", pct: share * 100))]
    end

# Glue between fields left in a field: a snippet that starts with " · " because the date
# separator changed. Added after the evals caught Sonnet shipping exactly that, 5 runs in 21.
def leftover_violations(organic)
  organic.each_with_index.flat_map do |item, i|
    next [] unless item.is_a?(Hash)

    TEXT_FIELDS.filter_map do |field|
      value = item[field]
      next unless value.is_a?(String) && value.match?(LEFTOVER)

      violation(:separator_left, "organic_results[#{i}].#{field} starts with a separator or has stray space: #{value[0, 60].inspect}")
    end
  end
end

# What a given URL's result says changes slowly. If one field differs from yesterday's parse
# on many of the same URLs, the parser is reading that field from the wrong place.
def drift_violations(organic, last_good)
  before = Array(last_good["organic_results"]).to_h { |o| [o["link"], o] }
  shared = organic.select { |o| o.is_a?(Hash) && before.key?(o["link"]) }
  return [] if shared.size < MIN_ORGANIC

  TEXT_FIELDS.filter_map do |field|
    changed = shared.reject { |o| o[field] == before[o["link"]][field] }
    next if changed.size < 2 || changed.size.fdiv(shared.size) < MAX_FIELD_DRIFT

    example = changed.first
    violation(:field_drift, "#{field} differs from yesterday's parse on #{changed.size} of #{shared.size} results, " \
                            "e.g. #{example[field].inspect[0, 70]} was #{before[example['link']][field].inspect[0, 70]}")
  end
end

    # The page shows more "Ad" or "Sponsored" labels than the parser returned ads. Added after the
    # evals caught a fix that dropped ads while every other check passed (evals/fake_agents/drops_ads.rb).
    # Pages that render ads from JSON have no labels in the HTML, so this can't see them.
    def ad_label_violations(html, ads)
      labels = Nokogiri::HTML5(html).xpath("//body//*[not(*)]").count { |node| node.text.strip.match?(AD_LABEL) }
      return [] if labels <= ads.size

      [violation(:ads_missing, "the page shows #{labels} ad labels but the parser returned #{ads.size} ads")]
    end

    def violation(code, detail) = Violation.new(code:, detail:)

    def blank?(value) = value.nil? || value.to_s.strip.empty?
  end
end
