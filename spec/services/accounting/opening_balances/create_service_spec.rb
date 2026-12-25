require "rails_helper"

RSpec.describe Accounting::OpeningBalances::CreateService do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1)) }
  let(:tenant) { create(:party, entity: entity) }

  describe ".call" do
    it "posts opening cash, tenant A/R, and security deposit balances excluded from Schedule E" do
      cash = entity.accounts.find_by!(key: "cash")
      ar = entity.accounts.find_by!(key: "tenant_receivable")
      dep_liab = entity.accounts.find_by!(key: "security_deposits_held")

      r1 = described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "5000.00", memo: "Bank cutover")
      r2 = described_class.call(entity: entity, account: ar, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount_cents: 120_000, tenancy: tenancy, party: tenant)
      r3 = described_class.call(entity: entity, account: dep_liab, direction: "credit", occurred_on: Date.new(2026, 1, 1), amount_cents: 200_000, tenancy: tenancy, party: tenant)

      expect(r1).to be_success
      expect(r2).to be_success
      expect(r3).to be_success

      ob1 = r1.value!.data[:opening_balance]
      expect(ob1).to be_posted
      entry = r1.value!.data[:journal_entry]
      expect(entry.event_type).to eq("opening_balance_posted")
      expect(entry.postings.sum(:amount_cents)).to eq(0)
      expect(TaxReporting::ScheduleEEventMap.classify_income_event(entry)).to eq(:excluded)

      row = Accounting::ActivityProjector.project(entry)
      expect(row.kind).to eq("opening_balance")
      expect(row.label).to include("Opening Balance")
      expect(row.amount_cents).to eq(500_000)

      # Reversing/voiding is also excluded from Schedule E
      void_res = Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: ob1)
      expect(void_res).to be_success
      expect(ob1.reload).to be_voided
      expect(TaxReporting::ScheduleEEventMap.classify_income_event(void_res.value!.data[:reversal_entry])).to eq(:excluded)
      expect(Accounting::ActivityProjector.project(void_res.value!.data[:reversal_entry]).reversal).to be(true)
      expect(Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: ob1).failure.code).to eq(:already_voided)
    end

    it "validates closed period, invalid inputs, and equity account guard" do
      cash = entity.accounts.find_by!(key: "cash")
      equity = entity.accounts.find_by!(key: "opening_balance_equity")
      entity.update!(books_closed_through: Date.new(2025, 12, 31))

      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2025, 12, 31), amount: "100").failure.code).to eq(:period_closed)
      expect(described_class.call(entity: entity, account: equity, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "100").failure.code).to eq(:invalid_account)
      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "0").failure.code).to eq(:invalid_input)
      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1)).failure.code).to eq(:invalid_input)
      expect(described_class.call(entity: entity, account: cash, direction: "bogus", occurred_on: Date.new(2026, 1, 1), amount: "100").failure.code).to eq(:validation_error)
      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: "bad-date", amount: "100").failure.code).to eq(:invalid_input)
      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: nil, amount: "100").failure.code).to eq(:invalid_input)
      expect(described_class.call(entity: nil, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "100").failure.code).to eq(:invalid_input)
      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "abc").failure.code).to eq(:invalid_input)
      expect(described_class.call(entity: entity, account_id: 999_999, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "100").failure.code).to eq(:not_found)
      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "100", property_id: 999_999).failure.code).to eq(:not_found)
      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "100", rentable_unit_id: 999_999).failure.code).to eq(:not_found)
      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "100", tenancy_id: 999_999).failure.code).to eq(:not_found)
      expect(described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "100", party_id: 999_999).failure.code).to eq(:not_found)
      expect(Accounting::OpeningBalances::VoidService.call(entity: create(:entity), opening_balance: build(:opening_balance)).failure.code).to eq(:not_found)
      expect(Accounting::OpeningBalances::VoidService.call(entity: nil, opening_balance: build(:opening_balance)).failure.code).to eq(:not_found)
      expect(Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: nil).failure.code).to eq(:not_found)

      unposted_ob = create(:opening_balance, entity: entity, account: cash)
      unposted_void = Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: unposted_ob)
      expect(unposted_void).to be_success
      expect(unposted_void.value!.data[:reversal_entry]).to be_nil

      # Active vs corrected projection on voided opening balance
      ob = described_class.call(entity: entity, account_id: cash.id, direction: "debit", occurred_on: "2026-02-01", amount: "500.00", property_id: property.id, rentable_unit_id: unit.id, tenancy_id: tenancy.id, party_id: tenant.id).value!.data[:opening_balance]
      ob_entry = ob.journal_entries.first!
      expect(Accounting::ActivityProjector.project(ob_entry).active?).to be(true)
      ob2 = described_class.call(entity: entity, account_id: cash.id, direction: "debit", occurred_on: Time.zone.parse("2026-03-01 12:00:00"), amount: "100.00").value!.data[:opening_balance]
      expect(Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: ob2, occurred_on: Date.new(2026, 3, 5))).to be_success
      expect(Accounting::ActivityProjector.project(ob2.journal_entries.first!).corrected?).to be(true)
      expect(Accounting::ActivityProjector.project(ob2.journal_entries.first!, as_of: Date.new(2026, 3, 2)).active?).to be(true)
      entity.update!(books_closed_through: Date.new(2026, 12, 31))
      expect(Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: ob).failure.code).to eq(:period_closed)

      entity_no_eq = create(:entity)
      other_cash = entity_no_eq.accounts.find_by!(key: "cash")
      entity_no_eq.accounts.where(key: "opening_balance_equity").delete_all
      expect(described_class.call(entity: entity_no_eq, account: other_cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount: "100").failure.code).to eq(:missing_account)

      other_prop = create(:property, entity: entity_no_eq)
      other_unit = create(:rentable_unit, property: other_prop)
      other_tenancy = create(:tenancy, rentable_unit: other_unit)
      other_party = create(:party, entity: entity_no_eq)
      invalid_ob = build(:opening_balance, entity: entity, account: other_cash, property: other_prop, rentable_unit: other_unit, tenancy: other_tenancy, party: other_party)
      expect(invalid_ob).not_to be_valid
      expect(invalid_ob.errors[:account]).to include("must belong to the same entity")
      expect(invalid_ob.errors[:property]).to include("must belong to the same entity")
      expect(invalid_ob.errors[:rentable_unit]).to include("must belong to the same entity")
      expect(invalid_ob.errors[:tenancy]).to include("must belong to the same entity")
      expect(invalid_ob.errors[:party]).to include("must belong to the same entity")

      equity_ob = build(:opening_balance, entity: entity, account: entity.accounts.find_by!(key: "opening_balance_equity"))
      expect(equity_ob).not_to be_valid
      expect(equity_ob.errors[:account]).to include("cannot target Opening Balance Equity directly")

      prop2 = create(:property, entity: entity)
      mismatched_ob = build(:opening_balance, entity: entity, account: cash, property: prop2, rentable_unit: unit)
      expect(mismatched_ob).not_to be_valid
      expect(mismatched_ob.errors[:rentable_unit]).to include("must belong to the selected property")
    end

    it "names the form field each failure is about" do
      cash = entity.accounts.find_by!(key: "cash")
      equity = entity.accounts.find_by!(key: "opening_balance_equity")
      base = { entity: entity, account: cash, direction: "debit", occurred_on: "2026-01-01", amount: "100" }
      field_for = ->(changes) { described_class.call(**base, **changes).failure.field }

      expect(field_for.call({ occurred_on: "" })).to eq(:occurred_on)
      expect(field_for.call({ account: nil })).to eq(:account_id)
      expect(field_for.call({ account: equity })).to eq(:account_id)
      expect(field_for.call({ amount: "0" })).to eq(:amount)
      expect(field_for.call({ tenancy_id: 999_999 })).to eq(:tenancy_id)
      expect(field_for.call({ property_id: 999_999 })).to eq(:property_id)
      expect(field_for.call({ party_id: 999_999 })).to eq(:party_id)
      # The form has no unit field.
      expect(field_for.call({ rentable_unit_id: 999_999 })).to be_nil

      entity.update!(books_closed_through: Date.new(2026, 1, 31))
      expect(field_for.call({})).to eq(:occurred_on)
    end

    it "refuses to void an imported deposit that a refund already relies on" do
      dep_liab = entity.accounts.find_by!(key: "security_deposits_held")
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      opening = described_class.call(entity: entity, account: dep_liab, direction: "credit", occurred_on: Date.new(2026, 1, 1), amount_cents: 200_000, tenancy: tenancy, party: tenant).value!.data[:opening_balance]

      refund = SecurityDepositTransactions::RefundService.call(security_deposit: deposit, party: tenant, amount_cents: 150_000, occurred_on: Date.new(2026, 2, 1))
      expect(refund).to be_success

      void = Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: opening)
      expect(void).to be_failure
      expect(void.failure.code).to eq(:negative_deposit_liability)
      expect(opening.reload).not_to be_voided
    end

    it "refuses an opening debit to the deposit liability that would take the held deposit negative" do
      dep_liab = entity.accounts.find_by!(key: "security_deposits_held")
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      expect(SecurityDepositTransactions::ReceiveService.call(security_deposit: deposit, party: tenant, amount_cents: 200_000, occurred_on: Date.new(2026, 1, 5))).to be_success
      expect(SecurityDepositTransactions::RefundService.call(security_deposit: deposit, party: tenant, amount_cents: 150_000, occurred_on: Date.new(2026, 2, 1))).to be_success

      too_much = described_class.call(entity: entity, account: dep_liab, direction: "debit", occurred_on: Date.new(2026, 3, 1), amount_cents: 100_000, tenancy: tenancy, party: tenant)
      expect(too_much).to be_failure
      expect(too_much.failure.code).to eq(:negative_deposit_liability)
      expect(entity.opening_balances.count).to eq(0)

      expect(described_class.call(entity: entity, account: dep_liab, direction: "debit", occurred_on: Date.new(2026, 3, 1), amount_cents: 50_000, tenancy: tenancy, party: tenant)).to be_success
    end

    it "posts a deposit balance that isn't tied to a tenancy, and voids it" do
      dep_liab = entity.accounts.find_by!(key: "security_deposits_held")

      result = described_class.call(entity: entity, account: dep_liab, direction: "credit", occurred_on: Date.new(2026, 1, 1), amount_cents: 200_000)
      expect(result).to be_success
      expect(Accounting::AccountBalanceQuery.call(account: dep_liab)).to eq(200_000)

      void = Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: result.value!.data[:opening_balance])
      expect(void).to be_success
      expect(Accounting::AccountBalanceQuery.call(account: dep_liab)).to eq(0)
    end

    it "records the unit it is given and that unit's property" do
      cash = entity.accounts.find_by!(key: "cash")

      result = described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount_cents: 10_000, rentable_unit: unit)

      expect(result).to be_success
      expect(result.value!.data[:opening_balance]).to have_attributes(rentable_unit: unit, property: property)
      expect(result.value!.data[:journal_entry].postings).to all(have_attributes(rentable_unit: unit, property: property))
    end

    it "rejects another entity's account" do
      foreign_cash = create(:entity).accounts.find_by!(key: "cash")

      result = described_class.call(entity: entity, account: foreign_cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount_cents: 10_000)

      expect(result).to be_failure
      expect(result.failure.code).to eq(:not_found)
    end

    it "reverses the entry once when two people void the same opening balance" do
      cash = entity.accounts.find_by!(key: "cash")
      opening = described_class.call(entity: entity, account: cash, direction: "debit", occurred_on: Date.new(2026, 1, 1), amount_cents: 10_000).value!.data[:opening_balance]
      # Both load the opening balance before either one voids it.
      first_copy = OpeningBalance.find(opening.id)
      second_copy = OpeningBalance.find(opening.id)

      expect(Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: first_copy)).to be_success

      expect {
        second = Accounting::OpeningBalances::VoidService.call(entity: entity, opening_balance: second_copy)
        expect(second).to be_failure
        expect(second.failure.code).to eq(:already_voided)
      }.not_to change(JournalEntry, :count)
    end
  end
end
