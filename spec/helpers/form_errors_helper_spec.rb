require "rails_helper"

RSpec.describe FormErrorsHelper, type: :helper do
  let(:party) { Party.new }

  it "counts one field in the singular" do
    party.errors.add(:display_name, "can't be blank")

    expect(helper.form_error_summary("Party couldn't be saved", party.errors))
      .to eq("Party couldn't be saved. 1 field needs a fix.")
  end

  it "counts several fields in the plural" do
    party.errors.add(:display_name, "can't be blank")
    party.errors.add(:party_type, "is not included in the list")

    expect(helper.form_error_summary("Party couldn't be saved", party.errors))
      .to eq("Party couldn't be saved. 2 fields need a fix.")
  end

  describe "#form_error_messages" do
    it "puts the form label in front of a Rails message" do
      party.errors.add(:display_name, :blank)

      expect(helper.form_error_messages(party.errors)).to eq([ "Legal or display name can't be blank" ])
    end

    it "shows a message that is already a sentence as written" do
      receipt = Receipt.new
      receipt.errors.add(:amount, "Amount must be greater than 0")

      expect(helper.form_error_messages(receipt.errors)).to eq([ "Amount must be greater than 0" ])
    end

    it "lists a repeated sentence once" do
      receipt = Receipt.new
      receipt.errors.add(:tenancy_id, "Tenancy is required")
      receipt.errors.add(:base, "Tenancy is required")

      expect(helper.form_error_messages(receipt.errors)).to eq([ "Tenancy is required" ])
    end
  end
end
