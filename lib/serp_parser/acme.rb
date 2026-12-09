# frozen_string_literal: true

require "nokogiri"
require_relative "text"

module SerpParser
  # Acme Search, a fictional engine that stands in for a real one in this demo.
  module Acme
    DATE_SEPARATOR = /\A[[:space:]]*—[[:space:]]*/

    module_function

    def parse(html)
      doc = Nokogiri::HTML5(html)
      {
        "query" => doc.at_css("input[name=q]")&.[]("value"),
        "total_results" => Text.integer(stats_text(doc)),
        "ads" => ads(doc),
        "organic_results" => organic_results(doc),
        "related_searches" => related_links(doc).map { |a| Text.squish(a.text) }
      }
    end

    # The 2026 layout draws every result as a div.mR3k card; the classic layout uses ol.organic.
    def cards?(doc)
      !doc.at_css("div.mR3k").nil?
    end

    def stats_text(doc)
      doc.at_css(cards?(doc) ? "#rcnt-stats" : ".stats")&.text
    end

    def related_links(doc)
      doc.css(cards?(doc) ? "#bres a" : ".related a")
    end

    def ads(doc)
      return card_ads(doc) if cards?(doc)

      doc.css(".ads .ad").each_with_index.map do |ad, i|
        link = ad.at_css("a.ad-title")
        {
          "position" => i + 1,
          "title" => Text.squish(link&.text),
          "link" => Text.unwrap_ad(link&.[]("href")),
          "displayed_link" => Text.squish(ad.at_css("cite")&.text)
        }
      end
    end

    def card_ads(doc)
      doc.css("#tads .pA7x").each_with_index.map do |ad, i|
        link = ad.at_css("a")
        {
          "position" => i + 1,
          "title" => Text.squish(ad.at_css("[role=heading]")&.text),
          "link" => Text.unwrap_ad(link&.[]("href")),
          "displayed_link" => Text.squish(ad.at_css(".pA7x-d")&.text)
        }
      end
    end

    def organic_results(doc)
      return card_organic_results(doc) if cards?(doc)

      doc.css("ol.organic > li.result").each_with_index.map do |item, i|
        link = item.at_css("h3 a")
        snippet = item.at_css(".snippet")
        date = snippet&.at_css(".date")
        {
          "position" => i + 1,
          "title" => Text.squish(link&.text),
          "link" => link&.[]("href"),
          "displayed_link" => Text.squish(item.at_css("cite")&.text),
          "date" => date && Text.squish(date.text),
          "snippet" => snippet && snippet_text(snippet, date),
          "sitelinks" => sitelinks(item)
        }.compact
      end
    end

    def snippet_text(node, date)
      text = Text.squish(node.text)
      return text unless date

      text.delete_prefix(Text.squish(date.text)).sub(DATE_SEPARATOR, "")
    end

    def card_organic_results(doc)
      doc.css("div.mR3k").each_with_index.map do |item, i|
        link = item.at_css("div.t0Qa > a")
        snippet = item.at_css(".d4Vg")
        date = snippet&.at_css(".d4Vg-dt")
        {
          "position" => i + 1,
          "title" => Text.squish(link&.at_css("h3")&.text),
          "link" => link&.[]("href"),
          "displayed_link" => Text.squish(item.at_css("cite")&.text),
          "date" => date && Text.squish(date.text),
          "snippet" => snippet && snippet_text(snippet, date),
          "sitelinks" => sitelinks(item, "table.s1Lk a")
        }.compact
      end
    end

    def sitelinks(item, selector = ".sitelinks a")
      links = item.css(selector).map { |a| { "title" => Text.squish(a.text), "link" => a["href"] } }
      links.empty? ? nil : links
    end
  end
end
