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
end
