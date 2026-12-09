# frozen_string_literal: true

require "json"
require "tempfile"
require_relative "shell"

module ParserLoop
  # Pull requests and issues through the gh CLI. The loop opens drafts only; a person merges.
  class GitHub
    LABEL = "parser-loop"

    def initialize(root)
      @root = root
    end

    def open_pr? = !list("pr").empty?

    def open_issue? = !list("issue").empty?

    def setup_git = gh!("auth", "setup-git")

    def create_pr(branch:, base:, title:, body:)
      ensure_label
      with_body(body) do |path|
        gh!("pr", "create", "--draft", "--base", base, "--head", branch, "--title", title,
            "--body-file", path, "--label", LABEL).strip
      end
    end

    def create_issue(title:, body:)
      return nil if open_issue?

      ensure_label
      with_body(body) { |path| gh!("issue", "create", "--title", title, "--body-file", path, "--label", LABEL).strip }
    end

    private

    def list(kind)
      JSON.parse(gh!(kind, "list", "--label", LABEL, "--state", "open", "--json", "number"))
    end

    def ensure_label
      gh!("label", "create", LABEL, "--color", "5319e7", "--description", "Opened by the parser loop", "--force")
    end

    def with_body(body)
      Tempfile.create(["parser-loop", ".md"]) do |file|
        file.write(body)
        file.close
        yield file.path
      end
    end

    def gh!(*args)
      result = Shell.run("gh", *args, chdir: @root, timeout: 120)
      raise "gh #{args.first(2).join(' ')} failed: #{result.tail(10)}" unless result.ok?

      result.stdout
    end
  end
end
