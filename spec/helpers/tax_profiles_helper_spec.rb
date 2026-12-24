require "rails_helper"

RSpec.describe TaxProfilesHelper, type: :helper do
  describe "#schedule_e_property_type_label" do
    it "hyphenates the compound types" do
      expect(helper.schedule_e_property_type_label("multi_family_residence")).to eq("Multi-family residence")
      expect(helper.schedule_e_property_type_label("self_rental")).to eq("Self-rental")
    end

    it "labels every type the model allows" do
      expect(described_class::SCHEDULE_E_PROPERTY_TYPE_LABELS.keys)
        .to match_array(PropertyTaxProfile::SCHEDULE_E_PROPERTY_TYPES)
    end

    it "humanizes a type it has no label for" do
      expect(helper.schedule_e_property_type_label("farm_land")).to eq("Farm land")
    end
  end

  describe "#schedule_e_property_type_options" do
    it "leads each label with its IRS code and keeps the stored value" do
      expect(helper.schedule_e_property_type_options).to include(
        [ "1 · Single-family residence", "single_family_residence" ],
        [ "7 · Self-rental", "self_rental" ]
      )
    end
  end
end
