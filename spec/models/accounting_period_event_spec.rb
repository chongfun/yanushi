require "rails_helper"

RSpec.describe AccountingPeriodEvent, type: :model do
  describe "associations and validations" do
    it { is_expected.to belong_to(:entity) }
    it { is_expected.to belong_to(:performed_by).class_name("User").optional }
    it { is_expected.to validate_presence_of(:action) }

    it "requires closed_through for close events" do
      event = described_class.new(entity: create(:entity), action: "close", closed_through: nil)
      expect(event).not_to be_valid
      expect(event.errors[:closed_through]).to be_present
    end

    it "requires reason for reopen events and normalizes blank reason strings" do
      event = described_class.new(entity: create(:entity), action: "reopen", reason: "   ")
      expect(event).not_to be_valid
      expect(event.errors[:reason]).to be_present
    end
  end
end
