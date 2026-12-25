require "rails_helper"

RSpec.describe Tenancies::StatementSummary, type: :service do
  let(:entity) { create(:entity) }
  let(:unit) { create(:rentable_unit, property: create(:property, entity: entity)) }
  let(:tenancy) { create(:tenancy, :month_to_month, rentable_unit: unit, commencement_date: Date.new(2025, 1, 1)) }
  let(:party) { create(:party, entity: entity) }
  let(:date_range) { Accounting::DateRange.new(year: 2026) }

  before do
    create(:rent_term, tenancy: tenancy, amount_cents: 150_000, effective_from: Date.new(2025, 1, 1), effective_until: nil)
    Accounting::ChartOfAccounts.ensure_for(entity)
  end

  def summary
    described_class.new(Accounting::TenantReceivableActivityQuery.call(tenancy: tenancy, date_range: date_range))
  end

  def charge(kind, cents, on)
    Charges::CreateService.call(tenancy: tenancy, charge_kind: kind, amount_cents: cents, charge_date: on).value!.data[:charge]
  end

  def pay(cents, on)
    Receipts::CreateService.call(
      tenancy: tenancy, payer_party: party, amount_cents: cents, received_on: on, payment_method: "check"
    ).value!.data[:receipt]
  end

  it "totals charges and payments so they add up to the closing balance" do
    charge("rent", 150_000, Date.new(2025, 12, 1))
    charge("rent", 150_000, Date.new(2026, 1, 1))
    pay(100_000, Date.new(2026, 1, 5))

    result = summary

    expect(result).to have_attributes(opening_cents: 150_000, charges_cents: 150_000, payments_cents: 100_000, closing_cents: 200_000)
    expect(result.opening_cents + result.charges_cents - result.payments_cents).to eq(result.closing_cents)
    expect(result.corrections?).to be false
    expect(result.unlisted_cents).to eq(0)
  end

  it "reports the balance change from entries the rows leave out" do
    charge("rent", 150_000, Date.new(2026, 1, 1))
    charge("late_fee", 5_000, Date.new(2026, 2, 10))
    pay(20_000, Date.new(2026, 2, 12))
    charge("rent", 150_000, Date.new(2026, 3, 1))
    full = Accounting::TenantReceivableActivityQuery.call(tenancy: tenancy, date_range: date_range)

    result = described_class.new(full.with(rows: full.rows.reject { |row| row.occurred_on.month == 2 }))

    expect(result).to have_attributes(charges_cents: 300_000, payments_cents: 0, unlisted_cents: -15_000, closing_cents: 285_000)
    expect(result.opening_cents + result.charges_cents - result.payments_cents + result.unlisted_cents).to eq(result.closing_cents)
  end

  it "counts a voided payment and its reversal together as nothing paid" do
    charge("rent", 150_000, Date.new(2026, 1, 1))
    Receipts::VoidService.call(receipt: pay(100_000, Date.new(2026, 1, 5)), reason: "Entered twice")

    result = summary
    payment, reversal = result.rows.last(2)

    expect(result).to have_attributes(charges_cents: 150_000, payments_cents: 0, closing_cents: 150_000, corrections?: true)
    expect(result.payment_received?(payment)).to be true
    expect(result.payment_reversal?(payment)).to be false
    expect(result.payment_received?(reversal)).to be false
    expect(result.payment_reversal?(reversal)).to be true
    expect(result.payment?(reversal)).to be true
  end

  it "counts a waived charge against the charges, and a forgiven amount as a credit" do
    late_fee = charge("late_fee", 5_000, Date.new(2026, 1, 2))
    Charges::VoidService.call(charge: late_fee, occurred_on: Date.new(2026, 1, 15))
    rent = charge("rent", 150_000, Date.new(2026, 2, 1))
    ChargeWaivers::CreateService.call(charge: rent, amount_cents: 2_500, occurred_on: Date.new(2026, 2, 20))

    result = summary

    expect(result).to have_attributes(charges_cents: 150_000, payments_cents: 2_500, closing_cents: 147_500)
    expect(result.rows.map { |row| result.payment?(row) }).to eq([ false, false, false, true ])
    expect(result.rows.map { |row| result.payment_received?(row) }).to all(be false)
  end
end
