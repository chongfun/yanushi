require "rails_helper"

RSpec.describe ImportedTransactions::VendorRuleResolver do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }

  it "matches longest pattern first and returns matched property and expense kind" do
    create(:vendor_rule, entity: entity, match_pattern: "home depot", vendor_name: "Home Depot", property: property, expense_kind: "supplies")
    specific = create(:vendor_rule, entity: entity, match_pattern: "home depot #1234", vendor_name: "Home Depot #1234", property: property, rentable_unit: unit, expense_kind: "repairs")

    result = described_class.call(entity: entity, text: "DEBIT CARD HOME DEPOT #1234 AUSTIN TX")
    expect(result.rule).to eq(specific)
    expect(result.matched_property_id).to eq(property.id)
    expect(result.matched_rentable_unit_id).to eq(unit.id)
    expect(result.suggested_expense_kind).to eq("repairs")
    expect(result.status).to eq("matched")
  end

  it "returns unmatched when no rule matches or text is blank" do
    create(:vendor_rule, entity: entity, match_pattern: "comcast", expense_kind: "utilities", property: nil)

    blank = described_class.call(entity: entity, text: "  ")
    expect(blank.rule).to be_nil
    expect(blank.status).to eq("unmatched")

    miss = described_class.call(entity: entity, text: "UNKNOWN VENDOR")
    expect(miss.rule).to be_nil
    expect(miss.status).to eq("unmatched")

    no_prop = described_class.call(entity: entity, text: "COMCAST INTERNET")
    expect(no_prop.rule).to be_present
    expect(no_prop.status).to eq("unmatched")
    expect(no_prop.suggested_expense_kind).to eq("utilities")
  end
end
