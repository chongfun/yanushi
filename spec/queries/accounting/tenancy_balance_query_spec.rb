require "rails_helper"

RSpec.describe Accounting::TenancyBalanceQuery do
  let(:user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, agreement_type: "month_to_month", commencement_date: Date.new(2025, 1, 1), termination_date: nil) }
  let!(:rent_term) do
    create(:rent_term, tenancy: tenancy, amount_cents: 200_000, effective_from: Date.new(2025, 1, 1), effective_until: nil)
  end
  let(:party) { create(:party, entity: user) }

  before do
    Accounting::ChartOfAccounts.ensure_for(user)
  end

  describe ".call and instance methods" do
    it "calculates current balance and balance_as_of from tenant_receivable postings" do
      # 2026-01-01: Rent $2,000
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 200_000,
        charge_date: Date.new(2026, 1, 1)
      )

      # 2026-01-05: Payment $750
      Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 75_000,
        received_on: Date.new(2026, 1, 5),
        payment_method: "cash"
      )

      # 2026-01-10: Late fee $50
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "late_fee",
        amount_cents: 5_000,
        charge_date: Date.new(2026, 1, 10)
      )

      # 2026-01-15: Apply deposit $500
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit,
        party: party,
        amount_cents: 100_000,
        occurred_on: Date.new(2026, 1, 2)
      )
      fee_charge = Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "other",
        amount_cents: 50_000,
        charge_date: Date.new(2026, 1, 1)
      ).value!.data[:charge]
      SecurityDepositTransactions::ApplyService.call(
        security_deposit: deposit,
        charge: fee_charge,
        amount_cents: 50_000,
        occurred_on: Date.new(2026, 1, 15)
      )

      # Total: 2000 - 750 + 50 + 500 (fee) - 500 (deposit applied) = 1300.00
      query = described_class.new(tenancy: tenancy)
      expect(query.balance_cents_as_of(Date.new(2026, 1, 31))).to eq(130_000)
      expect(query.balance_as_of(Date.new(2026, 1, 31))).to eq(BigDecimal("1300.00"))
      expect(query.current_balance).to eq(BigDecimal("1300.00"))
      expect(described_class.call(tenancy: tenancy, as_of: Date.new(2026, 1, 31))).to eq(BigDecimal("1300.00"))
    end

    it "handles nil tenancy or missing account gracefully" do
      expect(described_class.call(tenancy: nil)).to eq(BigDecimal("0.0"))
      expect(described_class.min_balance_cents_between(tenancy: nil, from: Date.new(2026, 1, 1))).to eq(0)

      tenancy_without_accounts = create(:tenancy)
      expect(described_class.min_balance_cents_between(tenancy: tenancy_without_accounts, from: Date.new(2026, 1, 1))).to eq(0)
    end
  end

  describe ".min_balance_cents_between" do
    it "returns the balance as of `from` when `from` is on or after `through`" do
      Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1)
      )

      expect(
        described_class.min_balance_cents_between(tenancy: tenancy, from: Date.new(2026, 11, 5), through: Date.new(2026, 11, 5))
      ).to eq(10_000)
    end

    it "captures an intervening settlement even when a later charge raises the balance again" do
      Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1)
      )
      Receipts::CreateService.call(
        tenancy: tenancy, payer_party: party, amount_cents: 10_000, received_on: Date.new(2026, 11, 5), payment_method: "zelle"
      )
      Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 12, 1)
      )

      expect(
        described_class.min_balance_cents_between(tenancy: tenancy, from: Date.new(2026, 11, 2), through: Date.new(2026, 12, 5))
      ).to eq(0)
    end

    it "returns the lowest partial balance across the range and nets same-day entries" do
      Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1)
      )
      Receipts::CreateService.call(
        tenancy: tenancy, payer_party: party, amount_cents: 6_000, received_on: Date.new(2026, 11, 5), payment_method: "zelle"
      )
      # Same-day charge + payment on Nov 10 leave the end-of-day balance above $40.
      Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 10)
      )
      Receipts::CreateService.call(
        tenancy: tenancy, payer_party: party, amount_cents: 5_000, received_on: Date.new(2026, 11, 10), payment_method: "zelle"
      )

      expect(
        described_class.min_balance_cents_between(tenancy: tenancy, from: Date.new(2026, 11, 2), through: Date.new(2026, 11, 15))
      ).to eq(4_000)
    end
  end
end
