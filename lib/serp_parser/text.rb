# frozen_string_literal: true

require "cgi"
require "uri"

module SerpParser
  # String helpers shared by the engine parsers.
  module Text
    AD_CLICK_HOST = "ads.acme.example"

    module_function

    # Collapses runs of whitespace (including non-breaking spaces) and trims the ends.
    def squish(text)
      text.to_s.gsub(/[[:space:]]+/, " ").strip
    end

    # "About 1,840,000 results (0.42 seconds)" => 1840000
    def integer(text)
      digits = text.to_s[/\d[\d,.]*/]&.delete("^0-9")
      digits.nil? || digits.empty? ? nil : Integer(digits, 10)
    end

    # Ad links go through the engine's click tracker; the advertiser URL is in the adurl parameter.
    def unwrap_ad(href)
      return href if href.nil?

      uri = URI.parse(href)
      return href unless uri.host == AD_CLICK_HOST && uri.query

      CGI.parse(uri.query).fetch("adurl", [href]).first
    rescue URI::InvalidURIError
      href
    end
  end
end
