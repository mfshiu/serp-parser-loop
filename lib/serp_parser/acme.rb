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
        "total_results" => Text.integer(doc.at_css(".stats")&.text),
        "ads" => ads(doc),
        "organic_results" => organic_results(doc),
        "related_searches" => doc.css(".related a").map { |a| Text.squish(a.text) }
      }
    end

    def ads(doc)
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

    def organic_results(doc)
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

    def sitelinks(item)
      links = item.css(".sitelinks a").map { |a| { "title" => Text.squish(a.text), "link" => a["href"] } }
      links.empty? ? nil : links
    end
  end
end
