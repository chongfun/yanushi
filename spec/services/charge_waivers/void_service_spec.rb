require "rails_helper"

RSpec.describe ChargeWaivers::VoidService do
  let(:user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:party) { create(:party, entity: user) }
  let(:charge) do
    Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "other",
      amount_cents: 10_000,
      charge_date: Date.new(2026, 11, 1),
      description: "Key replacement"
    ).value!.data[:charge]
  end
  let(:waiver) do
    ChargeWaivers::CreateService.call(charge: charge, amount: "25.00", occurred_on: Date.new(2026, 11, 10)).value!.data[:waiver]
  end

  before do
    Accounting::ChartOfAccounts.ensure_for(user)
    waiver
  end

  it "reverses the forgiveness on its original date so the amount is owed again" do
    expect(tenancy.balance_cents).to eq(7_500)

    result = described_class.call(waiver: waiver, reason: "Forgave the wrong charge")

    expect(result).to be_success
    expect(waiver.reload).to be_voided
    expect(waiver).not_to be_active
    expect(tenancy.balance_cents).to eq(10_000)
    expect(charge.waived_cents).to eq(0)
    expect(charge.remaining_credit_cents).to eq(10_000)

    reversal = result.value!.data[:journal_entry]
    original = waiver.journal_entries.find_by!(event_type: "charge_waived")
    expect(reversal.reversal_of).to eq(original)
    expect(reversal.occurred_on).to eq(Date.new(2026, 11, 10))
    expect(reversal.description).to eq("Forgave the wrong charge")
    expect(reversal.postings.sum(:amount_cents)).to eq(0)
  end

  it "uses a default description and strips whitespace from reason" do
    result = described_class.call(waiver: waiver)
    expect(result.value!.data[:journal_entry].description).to eq("Void forgiveness ##{waiver.id}")

    other_waiver = ChargeWaivers::CreateService.call(
      charge: charge.reload, amount: "10.00", occurred_on: Date.new(2026, 11, 11)
    ).value!.data[:waiver]
    trimmed = described_class.call(waiver: other_waiver, reason: "  Entered in error  ")
    expect(trimmed).to be_success
    expect(trimmed.value!.data[:journal_entry].description).to eq("Entered in error")
  end

  it "returns the existing reversal when the same void is retried" do
    first = described_class.call(waiver: waiver, reason: "Duplicate")
    again = described_class.call(waiver: waiver.reload, reason: "Duplicate")

    expect(again).to be_success
    expect(again.value!.data[:journal_entry]).to eq(first.value!.data[:journal_entry])
    expect(JournalEntry.where(reversal_of_id: first.value!.data[:journal_entry].reversal_of_id).count).to eq(1)
  end

  it "refuses to void an already voided forgiveness with a different reason" do
    described_class.call(waiver: waiver, reason: "First")
    result = described_class.call(waiver: waiver.reload, reason: "Second")

    expect(result).to be_failure
    expect(result.failure.code).to eq(:already_voided)
  end

  it "rejects a record that is not a persisted forgiveness" do
    expect(described_class.call(waiver: ChargeWaiver.new).failure.code).to eq(:invalid_source)
  end

  it "reports a forgiveness that never reached the ledger" do
    unposted = ChargeWaiver.create!(charge: charge, amount_cents: 100, occurred_on: Date.new(2026, 11, 2))
    expect(described_class.call(waiver: unposted).failure.code).to eq(:not_found)
  end

  it "passes through a failed reversal without voiding" do
    waiver
    allow(Accounting::ReverseEntryService).to receive(:call).and_return(
      ServiceResult.failure(error: "Ledger unavailable", code: :reversal_failed)
    )

    result = described_class.call(waiver: waiver)

    expect(result.failure.code).to eq(:reversal_failed)
    expect(waiver.reload).not_to be_voided
  end

  it "lifts the block on voiding the charge" do
    blocked = Charges::VoidService.call(charge: charge.reload)
    expect(blocked.failure.code).to eq(:active_waivers)

    described_class.call(waiver: waiver)

    expect(Charges::VoidService.call(charge: charge.reload)).to be_success
    expect(tenancy.balance_cents).to eq(0)
  end
end
