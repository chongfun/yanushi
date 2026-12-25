require "rails_helper"

RSpec.describe Receipts::ListQuery do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:other_property) { create(:property, entity: entity) }
  let(:tenancy) { create(:tenancy, rentable_unit: create(:rentable_unit, property: property)) }
  let(:other_tenancy) { create(:tenancy, rentable_unit: create(:rentable_unit, property: other_property)) }
  let(:alice) { create(:party, entity: entity, display_name: "Alice Walker") }
  let(:bob) { create(:party, entity: entity, display_name: "Bob Barker") }

  let!(:alice_receipt) do
    create(:receipt, :posted, tenancy: tenancy, payer_party: alice, amount_cents: 100_000,
                              received_on: Date.new(2026, 2, 1), external_reference: "ALPHA_1")
  end
  let!(:bob_receipt) do
    create(:receipt, :posted, tenancy: other_tenancy, payer_party: bob, amount_cents: 250_000,
                              received_on: Date.new(2025, 7, 4), external_reference: "BETA-9")
  end

  def list(**filters)
    described_class.call(entity: entity, **filters)
  end

  it "lists the entity's receipts, newest first" do
    create(:receipt, :posted)
    later_that_day = create(:receipt, :posted, tenancy: tenancy, payer_party: alice, received_on: alice_receipt.received_on,
                                               created_at: alice_receipt.created_at + 1.minute)

    expect(list.receipts.to_a).to eq([ later_that_day, alice_receipt, bob_receipt ])
  end

  it "finds a property's receipts through the tenancy's unit" do
    expect(list(property_id: other_property.id).receipts).to contain_exactly(bob_receipt)
  end

  it "keeps the receipts inside the dates, both ends included" do
    range = Accounting::DateRange.new(from: Date.new(2025, 7, 4), through: Date.new(2026, 1, 31))

    expect(list(date_range: range).receipts).to contain_exactly(bob_receipt)
    expect(list(date_range: Accounting::DateRange.new(year: 2026)).receipts).to contain_exactly(alice_receipt)
  end

  it "searches the payer's name and the reference, with wildcards as literals" do
    expect(list(search: "barker").receipts).to contain_exactly(bob_receipt)
    expect(list(search: "alpha_1").receipts).to contain_exactly(alice_receipt)
    expect(list(search: "alph__1").receipts).to be_empty
  end

  it "applies every filter together" do
    year = Accounting::DateRange.new(year: 2026)

    expect(list(property_id: property.id, date_range: year, search: "alice").receipts).to contain_exactly(alice_receipt)
    expect(list(property_id: property.id, date_range: year, search: "bob").receipts).to be_empty
  end

  it "totals the matching receipts, with voided ones apart and unposted ones left out" do
    create(:receipt, :voided, tenancy: tenancy, payer_party: alice, amount_cents: 60_000, received_on: Date.new(2026, 2, 2))
    create(:receipt, tenancy: tenancy, payer_party: alice, amount_cents: 7_000, received_on: Date.new(2026, 2, 3))

    expect(list).to have_attributes(received_total_cents: 350_000, voided_total_cents: 60_000)
    expect(list(property_id: property.id)).to have_attributes(received_total_cents: 100_000, voided_total_cents: 60_000)
    expect(list(search: "nobody")).to have_attributes(received_total_cents: 0, voided_total_cents: 0)
  end
end
