require "rails_helper"

RSpec.describe OpeningBalance, type: :model do
  let(:entity) { create(:entity) }
  let(:cash) { entity.accounts.find_by!(key: "cash") }
  let(:equity) { entity.accounts.find_by!(key: "opening_balance_equity") }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:party) { create(:party, entity: entity) }

  describe "validations" do
    it "is valid with entity, account, direction, amount_cents, and occurred_on" do
      ob = build(:opening_balance, entity: entity, account: cash, property: property, rentable_unit: unit, tenancy: tenancy, party: party, memo: "  Day 0  ")
      expect(ob).to be_valid
      expect(ob.memo).to eq("Day 0")
      expect(ob.accounting_entity).to eq(entity)
      expect(ob.active?).to be(true)
      expect(ob.posted?).to be(false)
      expect(ob.voided?).to be(false)
    end

    it "rejects opening_balance_equity directly and cross-entity associations" do
      expect(build(:opening_balance, entity: entity, account: equity)).not_to be_valid

      other_entity = create(:entity)
      other_prop = create(:property, entity: other_entity)
      other_unit = create(:rentable_unit, property: other_prop)
      other_tenancy = create(:tenancy, rentable_unit: other_unit)
      other_party = create(:party, entity: other_entity)
      other_cash = other_entity.accounts.find_by!(key: "cash")

      expect(build(:opening_balance, entity: entity, account: other_cash)).not_to be_valid
      expect(build(:opening_balance, entity: entity, account: cash, property: other_prop)).not_to be_valid
      expect(build(:opening_balance, entity: entity, account: cash, rentable_unit: other_unit)).not_to be_valid
      expect(build(:opening_balance, entity: entity, account: cash, property: property, rentable_unit: create(:rentable_unit, property: create(:property, entity: entity)))).not_to be_valid
      expect(build(:opening_balance, entity: entity, account: cash, tenancy: other_tenancy)).not_to be_valid
      expect(build(:opening_balance, entity: entity, account: cash, party: other_party)).not_to be_valid
      expect(build(:opening_balance, entity: nil, account: cash)).not_to be_valid
    end
  end
end
