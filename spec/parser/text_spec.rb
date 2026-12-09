# frozen_string_literal: true

RSpec.describe SerpParser::Text do
  it "squishes whitespace, including non-breaking spaces" do
    expect(described_class.squish("  a  b\n\tc ")).to eq("a b c")
  end

  it "reads result counts" do
    expect(described_class.integer("About 1,840,000 results (0.42 seconds)")).to eq(1_840_000)
    expect(described_class.integer("no number")).to be_nil
  end

  it "unwraps ad click URLs and leaves other links alone" do
    click = "https://ads.acme.example/click?adurl=https%3A%2F%2Fshop.example%2Fa%3Fb%3D1&id=a1"
    expect(described_class.unwrap_ad(click)).to eq("https://shop.example/a?b=1")
    expect(described_class.unwrap_ad("https://example.org/x")).to eq("https://example.org/x")
  end
end
