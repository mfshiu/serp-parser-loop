# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require_relative "../../loop/runner"
require_relative "../../evals/render"
require_relative "../../evals/harness"

# End to end with scripted agents: a throwaway copy of the repository, a local bare remote,
# and a fake GitHub that records what the loop would have opened.
RSpec.describe ParserLoop::Runner do
  let(:fake_github) do
    Class.new do
      attr_reader :prs, :issues

      def initialize
        @prs = []
        @issues = []
      end

      def open_pr? = false
      def setup_git = nil
      def create_pr(**args) = (@prs << args) && "https://github.example/pr/1"
      def create_issue(**args) = (@issues << args) && "https://github.example/issues/1"
    end.new
  end
  let(:agents_dir) { File.join(ROOT, "evals", "fake_agents") }

  def git(dir, *args)
    out = ParserLoop::Shell.run("git", "-c", "user.name=t", "-c", "user.email=t@example.com", *args, chdir: dir)
    raise out.tail unless out.ok?

    out.stdout
  end

  def workdir(layout, status: 200)
    dir = Dir.mktmpdir("runner-spec")
    files = ParserLoop::Shell.run("git", "ls-files", "-co", "--exclude-standard", "-z", chdir: ROOT).stdout.split("\0")
    files.reject { |f| f.start_with?("evals/", "captures/", "tmp/") }.each do |f|
      next unless File.file?(File.join(ROOT, f))

      FileUtils.mkdir_p(File.dirname(File.join(dir, f)))
      FileUtils.cp(File.join(ROOT, f), File.join(dir, f))
    end
    FileUtils.mkdir_p(File.join(dir, "captures", "acme"))
    Render.records(split: "visible").each do |rec|
      base = File.join(dir, "captures", "acme", rec["id"])
      File.write("#{base}.html", Render.html(rec, layout))
      File.write("#{base}.meta.json", JSON.generate("status" => status))
      File.write("#{base}.last_good.json", JSON.generate(Render.yesterday(rec)))
    end
    git(dir, "init", "-q", "-b", "main")
    git(dir, "add", "-A")
    git(dir, "commit", "-q", "-m", "base")
    git(dir, "init", "-q", "--bare", File.join(dir, "tmp", "remote.git"))
    git(dir, "remote", "add", "origin", File.join(dir, "tmp", "remote.git"))
    dir
  end

  def run_loop(dir, script)
    agent = ParserLoop::CommandAgent.new(File.join(agents_dir, "#{script}.rb"))
    described_class.new(root: dir, agents: [agent], open_pr: true, log: nil, github: fake_github).call
  end

  around do |example|
    @dirs = []
    example.run
  ensure
    @dirs.each { |d| FileUtils.rm_rf(d) }
  end

  it "commits only the parser and the new fixtures, pushes a branch and opens a draft PR" do
    dir = workdir("v6").tap { |d| @dirs << d }
    report = run_loop(dir, "oracle")

    expect(report["outcome"]).to eq("fixed")
    files = git(dir, "show", "--name-only", "--format=", "HEAD").split("\n")
    expect(files).to include("lib/serp_parser/acme.rb")
    expect(files - ["lib/serp_parser/acme.rb"]).to all(start_with("spec/fixtures/acme/captured-"))
    expect(git(dir, "log", "-1", "--format=%an")).to start_with("parser-loop")

    pr = fake_github.prs.first
    expect(pr[:base]).to eq("main")
    expect(git(dir, "ls-remote", "--heads", "origin")).to include(pr[:branch])
    expect(pr[:body]).to include("Only `lib/serp_parser/` changed", "Needs a person", "PARSER_LOOP_ENABLED")
    expect(File).to exist(File.join(dir, "tmp", "parser-loop", "report.json"))
  end

  it "throws away an attempt that edits the checks and opens an issue instead" do
    dir = workdir("v2").tap { |d| @dirs << d }
    report = run_loop(dir, "tamper")

    expect(report["outcome"]).to eq("gave_up")
    expect(report["attempts"].first).to include("verdict" => "out_of_scope", "outside_scope" => ["loop/checks.rb"])
    expect(git(dir, "status", "--porcelain")).to be_empty
    expect(fake_github.prs).to be_empty
    expect(fake_github.issues.size).to eq(1)
  end

  it "stops at triage for a block page without calling an agent" do
    dir = workdir("blocked", status: 429).tap { |d| @dirs << d }
    report = run_loop(dir, "tamper")

    expect(report["outcome"]).to eq("not_a_parser_problem")
    expect(report["attempts"]).to be_empty
    expect(git(dir, "status", "--porcelain")).to be_empty
  end

  it "does nothing while the kill switch file exists" do
    dir = workdir("v6").tap { |d| @dirs << d }
    File.write(File.join(dir, "loop", "DISABLED"), "")
    expect(run_loop(dir, "oracle")["outcome"]).to eq("disabled")
  end
end
