# frozen_string_literal: true

require "fileutils"
require_relative "shell"

module ParserLoop
  # The few git operations the loop needs. Discarding only ever touches paths the agent changed,
  # so running the loop in a working copy never deletes anything else.
  class Git
    Change = Data.define(:status, :path) do
      def untracked? = status == "??"
    end

    def initialize(root)
      @root = root
    end

    def changes
      out = git!("status", "--porcelain=v1", "-z", "--untracked-files=all")
      entries = out.split("\0")
      changes = []
      until entries.empty?
        entry = entries.shift
        status = entry[0, 2]
        changes << Change.new(status:, path: entry[3..])
        changes << Change.new(status:, path: entries.shift) if status.match?(/[RC]/)
      end
      changes
    end

    def changed_paths = changes.map(&:path).uniq

    def discard(changes)
      tracked, untracked = changes.partition { |c| !c.untracked? }
      git!("restore", "--source=HEAD", "--staged", "--worktree", "--", *tracked.map(&:path)) if tracked.any?
      untracked.each { |c| FileUtils.rm_f(File.join(@root, c.path)) }
    end

    def current_branch = git!("rev-parse", "--abbrev-ref", "HEAD").strip

    def switch_new(branch) = git!("switch", "-c", branch)

    def commit(paths, message, author:)
      git!("add", "--", *paths)
      env = { "GIT_AUTHOR_NAME" => author[:name], "GIT_AUTHOR_EMAIL" => author[:email],
              "GIT_COMMITTER_NAME" => author[:name], "GIT_COMMITTER_EMAIL" => author[:email] }
      git!("commit", "--quiet", "-m", message, env:)
    end

    def push(branch) = git!("push", "--quiet", "-u", "origin", branch)

    private

    def git!(*args, env: {})
      result = Shell.run("git", *args, chdir: @root, env:, timeout: 120)
      raise "git #{args.first} failed: #{result.tail(10)}" unless result.ok?

      result.stdout
    end
  end
end
