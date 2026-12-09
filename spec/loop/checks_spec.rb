# frozen_string_literal: true

require_relative "../../loop/checks"

RSpec.describe ParserLoop::Checks do
  let(:good) { JSON.parse(File.read(File.join(FIXTURES, "acme", "v1", "trail-shoes.json"), encoding: "UTF-8")) }

  def codes(result, **kw) = described_class.run(result, **kw).map(&:code)

  it "passes a correct parse" do
    expect(codes(good, last_good: good)).to be_empty
  end

  it "flags an empty result list" do
    expect(codes(good.merge("organic_results" => []))).to include(:too_few_organic)
  end

  it "flags redirect links that point at the engine" do
    redirected = good["organic_results"].map { |o| o.merge("link" => "https://acme.example/url?q=#{CGI.escape(o['link'])}") }
    expect(codes(good.merge("organic_results" => redirected))).to include(:engine_link)
  end

  it "flags ads counted as organic results" do
    ad = good["organic_results"].first.merge("link" => "https://ads.acme.example/click?adurl=https%3A%2F%2Fshop.example")
    organic = ([ad] + good["organic_results"]).each_with_index.map { |o, i| o.merge("position" => i + 1) }
    expect(codes(good.merge("organic_results" => organic))).to eq([:engine_link])
  end

  it "flags positions out of order and missing titles" do
    organic = good["organic_results"].dup
    organic[1] = organic[1].merge("position" => 5, "title" => " ")
    expect(codes(good.merge("organic_results" => organic))).to include(:bad_position, :missing_title)
  end

  it "flags a parse that shares few links with the last good one" do
    others = good["organic_results"].map { |o| o.merge("link" => "https://elsewhere.example/#{o['position']}") }
    expect(codes(good.merge("organic_results" => others), last_good: good)).to eq([:low_overlap])
  end

it "flags separator characters left at the start of a field" do
  organic = good["organic_results"].map { |o| o["date"] ? o.merge("snippet" => " · #{o['snippet']}") : o }
  expect(codes(good.merge("organic_results" => organic))).to include(:separator_left)
end

it "flags a field that changed on many of yesterday's URLs" do
  organic = good["organic_results"].map { |o| o.merge("title" => "#{o['title']} | Trail") }
  expect(codes(good.merge("organic_results" => organic), last_good: good)).to eq([:field_drift])
  one_changed = good["organic_results"].each_with_index.map { |o, i| i.zero? ? o.merge("snippet" => "new text") : o }
  expect(codes(good.merge("organic_results" => one_changed), last_good: good)).to be_empty
end

  it "flags ads that were dropped when the page labels them" do
    html = File.read(File.join(FIXTURES, "acme", "v1", "trail-shoes.html"), encoding: "UTF-8")
    expect(codes(good, html:)).to be_empty
    expect(codes(good.merge("ads" => []), html:)).to eq([:ads_missing])
  end

  it "can't see dropped ads without labels in the HTML" do
    # Known gap: pages that render ads from JSON. Only the evals catch it (hydrated-json + drops_ads).
    expect(codes(good.merge("ads" => []), last_good: good)).to be_empty
  end
end
