# frozen_string_literal: true

# Golden tests: every page under spec/fixtures/acme/<layout>/ must parse to the JSON beside it.
# The engine serves old and new markup at the same time, so every layout ever seen stays here.
RSpec.describe SerpParser::Acme do
  pages = Dir[File.join(FIXTURES, "acme", "*", "*.html")].sort

  it "has fixtures to check" do
    expect(pages).not_to be_empty
  end

  pages.each do |page|
    name = page.delete_prefix("#{FIXTURES}/")

    it "parses #{name}" do
      expected = JSON.parse(File.read(page.sub(/\.html\z/, ".json"), encoding: "UTF-8"))
      actual = described_class.parse(File.read(page, encoding: "UTF-8"))

      expect(actual).to eq(expected)
    end
  end
end
