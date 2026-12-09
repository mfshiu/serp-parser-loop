# frozen_string_literal: true

module ParserLoop
  # The agent may change parser code and nothing else. Specs, fixtures and checks are how a fix is
  # judged, and loop/, bin/ and the workflows are how it ships, so an attempt that touches any of
  # them is thrown away whole. The harness permissions say the same thing; this is the second lock.
  module ScopeGuard
    ALLOWED = [
      %r{\Alib/serp_parser\.rb\z},
      %r{\Alib/serp_parser/.+\.rb\z}
    ].freeze

    module_function

    def violations(paths)
      paths.reject { |path| ALLOWED.any? { |pattern| pattern.match?(path) } }
    end
  end
end
