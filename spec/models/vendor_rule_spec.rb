require "rails_helper"

RSpec.describe VendorRule, type: :model do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }

  describe "validations and normalization" do
    it "is valid with entity, match_pattern, and expense_kind" do
      rule = build(:vendor_rule, entity: entity, property: property, rentable_unit: unit, match_pattern: "  HOME   DEPOT  ", vendor_name: "  Home Depot  ", expense_kind: "repairs")
      expect(rule).to be_valid
      expect(rule.match_pattern).to eq("home depot")
      expect(rule.vendor_name).to eq("Home Depot")
    end

    it "enforces uniqueness of match_pattern per entity" do
      create(:vendor_rule, entity: entity, match_pattern: "Pacific Gas", expense_kind: "utilities")
      dup = build(:vendor_rule, entity: entity, match_pattern: "pacific  gas", expense_kind: "utilities")
      expect(dup).not_to be_valid

      other_entity = create(:entity)
      other_rule = build(:vendor_rule, entity: other_entity, match_pattern: "pacific gas", expense_kind: "utilities")
      expect(other_rule).to be_valid
    end

    it "validates property and rentable_unit belong to the same entity and property" do
      other_entity = create(:entity)
      other_property = create(:property, entity: other_entity)
      other_prop_same_entity = create(:property, entity: entity)
      foreign_unit = create(:rentable_unit, property: other_prop_same_entity)

      expect(build(:vendor_rule, entity: entity, property: other_property, expense_kind: "repairs")).not_to be_valid
      expect(build(:vendor_rule, entity: entity, property: property, rentable_unit: foreign_unit, expense_kind: "repairs")).not_to be_valid
      expect(build(:vendor_rule, entity: entity, rentable_unit: create(:rentable_unit, property: other_property), expense_kind: "repairs")).not_to be_valid
    end
  end

  describe "#matches?" do
    it "performs case-insensitive normalized substring matching" do
      rule = create(:vendor_rule, entity: entity, match_pattern: "city water", expense_kind: "utilities")
      expect(rule.accounting_entity).to eq(entity)
      expect(rule.matches?("ACH DEBIT CITY   WATER UTIL #441")).to be(true)
      expect(rule.matches?("COMCAST CABLE")).to be(false)
      expect(rule.matches?("")).to be(false)
    end
  end
end
