require "rails_helper"

RSpec.describe Transfers::VoidService, type: :service do
  let(:entity) { create(:entity) }
  let(:operating) { entity.default_operating_account }
  let(:escrow) { create(:account, :escrow_cash, entity: entity) }

  let!(:transfer) do
    Transfers::CreateService.call(
      entity: entity,
      from_account: operating,
      to_account: escrow,
      amount: "300.00",
      occurred_on: Date.current
    ).value!.data[:transfer]
  end

  it "reverses the posted journal entry and marks the transfer voided" do
    res = described_class.call(transfer: transfer, reason: "Duplicate bank transfer")
    expect(res).to be_success

    transfer.reload
    expect(transfer).to be_voided
    expect(transfer).not_to be_active

    reversal = res.value!.data[:journal_entry]
    expect(reversal.event_type).to eq("reversal")
    expect(reversal.description).to eq("Duplicate bank transfer")
    expect(reversal.reversal_of).to eq(transfer.journal_entries.find_by!(event_type: "transfer_posted"))
    expect(reversal.postings.sum(:amount_cents)).to eq(0)
  end

  it "guards against voiding twice, unposted, superseded, or closed periods" do
    expect(described_class.call(transfer: nil)).to be_failure

    unposted = create(:transfer, entity: entity, from_account: operating, to_account: escrow)
    unposted_res = described_class.call(transfer: unposted)
    expect(unposted_res).to be_failure
    expect(unposted_res.failure.code).to eq(:not_found)

    entity.update!(books_closed_through: Date.current)
    closed_res = described_class.call(transfer: transfer, reason: "Too late")
    expect(closed_res).to be_failure
    expect(closed_res.failure.code).to eq(:period_closed)

    entity.update!(books_closed_through: nil)
    expect(described_class.call(transfer: transfer)).to be_success

    again = described_class.call(transfer: transfer)
    expect(again).to be_failure
    expect(again.failure.code).to eq(:already_voided)

    rep_res = Transfers::CorrectService.call(
      transfer: Transfers::CreateService.call(entity: entity, from_account: operating, to_account: escrow, amount: "50.00", occurred_on: Date.current).value!.data[:transfer],
      amount: "60.00"
    )
    superseded_res = described_class.call(transfer: rep_res.value!.data[:original].reload)
    expect(superseded_res).to be_failure
    expect(superseded_res.failure.code).to eq(:already_superseded)
  end
end
