# frozen_string_literal: true

require "nokogiri"

module ParserLoop
  # Decides, without a model, what kind of problem a capture has. Only "parser_broken" goes to the agent:
  # a block page or an empty response is a proxy or fetch problem, and no parser change can fix it.
  module Triage
    BLOCK_STATUSES = [403, 429, 503].freeze
    BLOCK_MARKERS = /unusual traffic|captcha|are you a robot|access denied/i
    MIN_BYTES = 512

    module_function

    # => "ok", "blocked", "fetch_error", "empty" or "parser_broken"
    def classify(html:, status:, error:, violations:)
      return "blocked" if BLOCK_STATUSES.include?(status) || block_page?(html)
      return "fetch_error" if status.to_i >= 400
      return "empty" if html.bytesize < MIN_BYTES
      return "ok" if error.nil? && violations.empty?

      "parser_broken"
    end

    # Looks at the title and main heading only, so a result page *about* captchas isn't a block page.
    def block_page?(html)
      doc = Nokogiri::HTML5(html)
      [doc.at_css("title"), doc.at_css("h1")].compact.any? { |node| node.text.match?(BLOCK_MARKERS) }
    end
  end
end
