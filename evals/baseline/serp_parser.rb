# frozen_string_literal: true

require_relative "serp_parser/text"
require_relative "serp_parser/acme"

# Turns search engine result pages into structured JSON.
module SerpParser
  ENGINES = { "acme" => Acme }.freeze

  def self.parse(engine, html)
    ENGINES.fetch(engine).parse(html)
  end
end
