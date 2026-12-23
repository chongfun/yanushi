require "rails_helper"

RSpec.describe DateParser do
  describe ".parse" do
    let(:date) { Date.new(2025, 1, 10) }

    it "reads date strings" do
      expect(described_class.parse("2025-01-10")).to eq(date)
      expect(described_class.parse(" 2025-01-10 ")).to eq(date)
      expect(described_class.parse("Jan 10, 2025")).to eq(date)
    end

    it "reads a two-digit year as this century, not as year 25" do
      expect(described_class.parse("25-01-10")).to eq(date)
    end

    it "keeps dates and drops the time from times" do
      expect(described_class.parse(date)).to eq(date)
      expect(described_class.parse(Time.zone.local(2025, 1, 10, 23, 30))).to eq(date)
      expect(described_class.parse(DateTime.new(2025, 1, 10, 9))).to be_an_instance_of(Date).and eq(date)
    end

    it "returns nil for blank and unreadable values" do
      [ nil, "", "  ", "not a date", "2025-02-30", :not_set ].each do |value|
        expect(described_class.parse(value)).to be_nil, "expected #{value.inspect} to be nil"
      end
    end

    it "returns nil for a string longer than Ruby will parse" do
      expect(described_class.parse("2025-01-10" * 50)).to be_nil
    end
  end
end
