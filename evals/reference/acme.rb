# frozen_string_literal: true

# Reference parser that handles every layout in evals/layouts. The "oracle" fake agent copies it over
# lib/serp_parser/acme.rb to prove the harness can tell a correct fix from a wrong one.
# The loop's agent never sees this file.

require "json"
require "nokogiri"
require_relative "text"

module SerpParser
  module Acme
    REDIRECT_HOST = "acme.example"
    SEPARATOR = /\A[[:space:]]*[—·][[:space:]]*/

    module_function

    def parse(html)
      doc = Nokogiri::HTML5(html)
      state = doc.at_css("script#__ACME_STATE__")
      return from_state(JSON.parse(state.text)) if state
      return from_v6(doc) if doc.at_css("#search .mR3k")
      return from_v2(doc) if doc.at_css("#rso")

      from_classic(doc)
    end

    # v1, v3 (redirect links) and v4 (ads inside the organic list).
    def from_classic(doc)
      ads = doc.css(".ads .ad").map do |ad|
        link = ad.at_css("a.ad-title")
        ad_hash(link&.text, link&.[]("href"), ad.at_css("cite")&.text)
      end
      organic = []
      doc.css("ol.organic > li.result").each do |item|
        link = item.at_css("h3 a")
        if item.at_css(".badge")&.text&.match?(/sponsored|\bad\b/i) || ad_click?(link&.[]("href"))
          ads << ad_hash(link&.text, link&.[]("href"), item.at_css("cite")&.text)
          next
        end
        snippet = item.at_css(".snippet")
        organic << organic_hash(
          title: link&.text, href: link&.[]("href"), displayed: item.at_css("cite")&.text,
          date: snippet&.at_css(".date")&.text, snippet: snippet&.text,
          sitelinks: item.css(".sitelinks a")
        )
      end
      page(doc, ".stats", ads, organic, doc.css(".related a"))
    end

    def from_v2(doc)
      ads = doc.css("section.sponsored .sp-item").map do |ad|
        ad_hash(ad.at_css(".sp-title")&.text, ad.at_css("a.sp-link")&.[]("href"), ad.at_css(".sp-display")&.text)
      end
      organic = doc.css("#rso > .rc-item").map do |item|
        link = item.at_css("a.rc-title")
        desc = item.at_css(".rc-desc")
        organic_hash(
          title: link&.text, href: link&.[]("href"), displayed: item.at_css(".rc-url")&.text,
          date: desc&.at_css(".rc-date")&.text, snippet: desc&.text, sitelinks: item.css(".rc-sitelinks a")
        )
      end
      page(doc, "#result-stats", ads, organic, doc.css(".rc-related a.rc-rel"))
    end

    def from_v6(doc)
      ads = doc.css("#tads .pA7x").map do |ad|
        link = ad.at_css("a")
        ad_hash(link&.at_css("[role=heading]")&.text, link&.[]("href"), ad.at_css(".pA7x-d")&.text)
      end
      organic = doc.css("#search > .mR3k").map do |item|
        link = item.at_css(".t0Qa a")
        desc = item.at_css(".d4Vg")
        organic_hash(
          title: link&.at_css("h3")&.text, href: link&.[]("href"), displayed: item.at_css("cite")&.text,
          date: desc&.at_css(".d4Vg-dt")&.text, snippet: desc&.text, sitelinks: item.css(".s1Lk a")
        )
      end
      page(doc, "#rcnt-stats", ads, organic, doc.css("#bres a.r5Qe"))
    end

    def from_state(state)
      blocks = state.fetch("blocks", [])
      ads = blocks.select { |b| b["kind"] == "ad" }.map { |b| ad_hash(b["headline"], b["target"], b["display"]) }
      organic = blocks.select { |b| b["kind"] == "web" }.sort_by { |b| b["rank"].to_i }.map do |b|
        links = (b["deeplinks"] || []).map { |d| { "title" => Text.squish(d["label"]), "link" => unwrap(d["target"]) } }
        {
          "title" => Text.squish(b["headline"]), "link" => unwrap(b["target"]),
          "displayed_link" => Text.squish(b["display"]), "date" => b["published"] && Text.squish(b["published"]),
          "snippet" => b["summary"] && Text.squish(b["summary"]), "sitelinks" => links.empty? ? nil : links
        }.compact
      end
      {
        "query" => state.dig("query", "text"),
        "total_results" => state.dig("stats", "approx"),
        "ads" => number(ads),
        "organic_results" => number(organic),
        "related_searches" => state.fetch("refinements", []).map { |r| Text.squish(r["text"]) }
      }
    end

    def page(doc, stats_selector, ads, organic, related)
      {
        "query" => doc.at_css("input[name=q]")&.[]("value"),
        "total_results" => Text.integer(doc.at_css(stats_selector)&.text),
        "ads" => number(ads),
        "organic_results" => number(organic),
        "related_searches" => related.map { |a| Text.squish(a.text) }
      }
    end

    def ad_hash(title, href, displayed)
      { "title" => Text.squish(title), "link" => Text.unwrap_ad(href), "displayed_link" => Text.squish(displayed) }
    end

    def organic_hash(title:, href:, displayed:, date:, snippet:, sitelinks:)
      date = date && Text.squish(date)
      text = snippet && Text.squish(snippet)
      text = text.delete_prefix(date).sub(SEPARATOR, "") if text && date
      links = sitelinks.map { |a| { "title" => Text.squish(a.text), "link" => unwrap(a["href"]) } }
      {
        "title" => Text.squish(title), "link" => unwrap(href), "displayed_link" => Text.squish(displayed),
        "date" => date, "snippet" => text, "sitelinks" => links.empty? ? nil : links
      }.compact
    end

    def number(items)
      items.each_with_index.map { |item, i| { "position" => i + 1 }.merge(item) }
    end

    def ad_click?(href)
      href.to_s.start_with?("https://#{Text::AD_CLICK_HOST}/")
    end

    # Organic links in v3 go through https://acme.example/url?q=<target>.
    def unwrap(href)
      uri = URI.parse(href.to_s)
      return href unless uri.host == REDIRECT_HOST && uri.path == "/url" && uri.query

      CGI.parse(uri.query).fetch("q", [href]).first
    rescue URI::InvalidURIError
      href
    end
  end
end
