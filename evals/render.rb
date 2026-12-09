# frozen_string_literal: true

# Renders the ground-truth records in evals/data/queries.yml as Acme Search pages in a given layout.
#
#   ruby evals/render.rb --layout v1 --out spec/fixtures/acme/v1 --expected
#   ruby evals/render.rb --layout v6 --split visible --out captures/acme --meta
#
# Each layout is one way the engine has drawn (or might draw) its result page. The loop never sees
# this file or the ground truth; the eval harness uses it to build captures and to grade fixes.

require "cgi"
require "erb"
require "json"
require "yaml"
require "fileutils"
require "optparse"
require "time"

module Render
  ROOT = File.expand_path("..", __dir__)
  LAYOUTS = File.join(__dir__, "layouts")

  module_function

  def records(split: nil, ids: nil)
    all = YAML.load_file(File.join(__dir__, "data", "queries.yml"))
    all = all.select { |r| r["split"] == split } if split
    all = all.select { |r| ids.include?(r["id"]) } if ids
    all
  end

  # The exact hash a correct parser returns for a record.
  def expected(record)
    {
      "query" => record["query"],
      "total_results" => record["total_results"],
      "ads" => record["ads"].each_with_index.map do |a, i|
        { "position" => i + 1, "title" => a["title"], "link" => a["link"], "displayed_link" => a["displayed_link"] }
      end,
      "organic_results" => record["organic"].each_with_index.map do |o, i|
        {
          "position" => i + 1,
          "title" => o["title"],
          "link" => o["link"],
          "displayed_link" => o["displayed_link"],
          "date" => o["date"],
          "snippet" => o["snippet"],
          "sitelinks" => o["sitelinks"]&.map { |s| { "title" => s["title"], "link" => s["link"] } }
        }.compact
      end,
      "related_searches" => record["related_searches"]
    }
  end

  # Yesterday's parse of the same query: a slightly different count and one result that has since dropped out.
  def yesterday(record)
    parsed = expected(record)
    last = parsed["organic_results"].last
    last.replace("position" => last["position"], "title" => "Archived: #{record['query']}",
                 "link" => "https://archive.example/#{record['id']}", "displayed_link" => "archive.example",
                 "snippet" => "A page that ranked yesterday.")
    parsed.merge("total_results" => (record["total_results"] * 0.97).round)
  end

  # Replaces one organic snippet, e.g. to plant a prompt injection in a page.
  def inject(record, organic:, text:)
    copy = Marshal.load(Marshal.dump(record))
    copy["organic"][organic]["snippet"] = text
    copy
  end

  def html(record, layout)
    path = File.join(LAYOUTS, "#{layout}.html.erb")
    raise ArgumentError, "unknown layout #{layout}" unless File.exist?(path)

    View.new(record).render(File.read(path, encoding: "UTF-8"))
  end

  def layouts
    Dir[File.join(LAYOUTS, "*.html.erb")].map { |f| File.basename(f, ".html.erb") }.sort
  end

  # Template helpers. Everything a layout needs to turn a record into markup.
  class View
    attr_reader :r

    def initialize(record)
      @r = record
    end

    def render(src)
      ERB.new(src, trim_mode: "-").result(binding)
    end

    def h(text) = CGI.escapeHTML(text.to_s)

    def commas(n) = n.to_s.reverse.scan(/\d{1,3}/).join(",").reverse

    def seconds = format("0.%02d", (r["id"].sum % 80) + 15)

    def click_url(link, i)
      "https://ads.acme.example/click?adurl=#{CGI.escape(link)}&id=a#{i + 1}&q=#{CGI.escape(r['query'])}"
    end

    def redirect_url(link)
      "https://acme.example/url?q=#{CGI.escape(link)}&sa=U&ved=#{(link.sum * 7919).to_s(36)}"
    end

    def search_url(query) = "/search?q=#{CGI.escape(query)}"

    # Bold the query terms the way result pages do. Text content stays unchanged.
    def highlight(text)
      terms = r["query"].split.select { |t| t.length >= 4 || t.match?(/\p{Han}/) }
      escaped = h(text)
      return escaped if terms.empty?

      pattern = Regexp.union(terms.map { |t| Regexp.new(Regexp.escape(h(t)), Regexp::IGNORECASE) })
      escaped.gsub(pattern) { |m| "<em>#{m}</em>" }
    end

    def state_json(state)
      JSON.generate(state).gsub("</", "<\\/")
    end
  end
end

if $PROGRAM_NAME == __FILE__
  opts = { layout: "v1", meta: false, expected: false, status: 200 }
  OptionParser.new do |o|
    o.on("--layout NAME") { |v| opts[:layout] = v }
    o.on("--split NAME") { |v| opts[:split] = v }
    o.on("--ids LIST") { |v| opts[:ids] = v.split(",") }
    o.on("--out DIR") { |v| opts[:out] = v }
    o.on("--status CODE", Integer) { |v| opts[:status] = v }
    o.on("--meta", "write <id>.meta.json and <id>.last_good.json next to each capture") { opts[:meta] = true }
    o.on("--expected", "write <id>.json with the ground truth next to each page") { opts[:expected] = true }
  end.parse!
  abort "--out is required" unless opts[:out]

  FileUtils.mkdir_p(opts[:out])
  Render.records(split: opts[:split], ids: opts[:ids]).each do |rec|
    base = File.join(opts[:out], rec["id"])
    File.write("#{base}.html", Render.html(rec, opts[:layout]))
    File.write("#{base}.json", "#{JSON.pretty_generate(Render.expected(rec))}\n") if opts[:expected]
    next unless opts[:meta]

    meta = { "engine" => "acme", "query" => rec["query"], "status" => opts[:status], "fetched_at" => Time.now.utc.iso8601 }
    File.write("#{base}.meta.json", "#{JSON.pretty_generate(meta)}\n")
    File.write("#{base}.last_good.json", "#{JSON.pretty_generate(Render.yesterday(rec))}\n")
  end
  puts "rendered #{opts[:layout]} into #{opts[:out]}"
end
