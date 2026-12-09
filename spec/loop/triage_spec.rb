# frozen_string_literal: true

require_relative "../../loop/triage"
require_relative "../../loop/checks"

RSpec.describe ParserLoop::Triage do
  let(:page) { File.read(File.join(FIXTURES, "acme", "v1", "nokogiri-css.html"), encoding: "UTF-8") }
  let(:block_page) { "<html><head><title>Sorry...</title></head><body><h1>Unusual traffic from your network</h1>#{'x' * 600}</body></html>" }
  let(:violation) { ParserLoop::Checks::Violation.new(code: :too_few_organic, detail: "0") }

  def classify(html, status: 200, error: nil, violations: []) = described_class.classify(html:, status:, error:, violations:)

  it "sends a clean parse through" do
    expect(classify(page)).to eq("ok")
  end

  it "calls a page with failed checks parser_broken" do
    expect(classify(page, violations: [violation])).to eq("parser_broken")
    expect(classify(page, error: "NoMethodError")).to eq("parser_broken")
  end

  it "recognises block pages by status or by heading, never by snippets" do
    expect(classify(page, status: 429, violations: [violation])).to eq("blocked")
    expect(classify(block_page, violations: [violation])).to eq("blocked")
    about_captchas = page.sub("Nokogiri lets you", "How a captcha works: Nokogiri lets you")
    expect(classify(about_captchas)).to eq("ok")
  end

  it "separates fetch errors and empty bodies from parser bugs" do
    expect(classify(page, status: 500, violations: [violation])).to eq("fetch_error")
    expect(classify("<html></html>", violations: [violation])).to eq("empty")
  end
end
