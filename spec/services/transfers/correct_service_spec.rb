require "rails_helper"

RSpec.describe Transfers::CorrectService, type: :service do
  let(:entity) { create(:entity) }
  let(:operating) { entity.default_operating_account }
  let(:escrow) { create(:account, :escrow_cash, entity: entity) }
  let(:card) { create(:account, :credit_card, entity: entity) }

  let!(:transfer) do
    Transfers::CreateService.call(
      entity: entity,
      from_account: operating,
      to_account: card,
      amount: "100.00",
      occurred_on: Date.current,
      memo: "Original payoff"
    ).value!.data[:transfer]
  end

  it "voids and supersedes the original transfer and posts a replacement" do
    res = described_class.call(
      transfer: transfer,
      to_account: escrow,
      amount: "175.50",
      memo: "Corrected to escrow"
    )
    expect(res).to be_success

    original = res.value!.data[:original].reload
    replacement = res.value!.data[:replacement].reload

    expect(original).to be_voided
    expect(original).to be_superseded
    expect(original.superseded_by).to eq(replacement)
    expect(replacement.amount_cents).to eq(17_550)
    expect(replacement.to_account).to eq(escrow)
    expect(replacement.memo).to eq("Corrected to escrow")
  end

  it "rejects invalid records, cross-entity accounts, bad dates/amounts, and voided or mismatched superseded transfers" do
    expect(described_class.call(transfer: nil)).to be_failure

    unposted = create(:transfer, entity: entity, from_account: operating, to_account: escrow)
    expect(described_class.call(transfer: unposted).failure.code).to eq(:not_found)

    expect(described_class.call(transfer: transfer, occurred_on: "bad-date").failure.code).to eq(:invalid_input)
    expect(described_class.call(transfer: transfer, occurred_on: Date.current, amount: "100.00").success?).to be(true)
    # Use a fresh active transfer for remaining error checks
    fresh = Transfers::CreateService.call(
      entity: entity, from_account: operating, to_account: card, amount: "50.00", occurred_on: Date.current
    ).value!.data[:transfer]

    expect(described_class.call(transfer: fresh, amount: "0").failure.code).to eq(:invalid_amount)
    expect(described_class.call(transfer: fresh, amount_cents: -50).failure.code).to eq(:invalid_amount)
    expect(described_class.call(transfer: fresh, amount: 15.5).success?).to be(true)

    fresh2 = Transfers::CreateService.call(
      entity: entity, from_account: operating, to_account: card, amount: "60.00", occurred_on: Date.current
    ).value!.data[:transfer]
    expect(described_class.call(transfer: fresh2, amount: "12.345").failure.code).to eq(:invalid_amount)

    entity.update!(books_closed_through: Date.current)
    expect(described_class.call(transfer: fresh2, amount: "70.00").failure.code).to eq(:period_closed)
    entity.update!(books_closed_through: nil)

    other_entity = create(:entity)
    other_acct = create(:account, :operating_cash, entity: other_entity)
    expect(described_class.call(transfer: fresh2, from_account: other_acct).failure.code).to eq(:ownership_mismatch)
    expect(described_class.call(transfer: fresh2, to_account: other_acct).failure.code).to eq(:ownership_mismatch)

    invalid_res = described_class.call(transfer: fresh2, from_account: operating, to_account: operating)
    expect(invalid_res).to be_failure
    expect(fresh2.reload).not_to be_voided

    # Idempotent vs conflicting superseded correction
    ok_cor = described_class.call(transfer: fresh2, amount_cents: 12_500, external_reference: "REF-1")
    expect(ok_cor).to be_success
    idem = described_class.call(transfer: fresh2.reload, amount_cents: 12_500, external_reference: "REF-1")
    expect(idem).to be_success
    mismatch = described_class.call(transfer: fresh2.reload, amount_cents: 13_000)
    expect(mismatch).to be_failure
    expect(mismatch.failure.code).to eq(:already_superseded)

    replacement = ok_cor.value!.data[:replacement]
    Transfers::VoidService.call(transfer: replacement, reason: "Voided")
    voided_res = described_class.call(transfer: replacement.reload, amount: "200.00")
    expect(voided_res).to be_failure
    expect(voided_res.failure.code).to eq(:already_voided)
  end
end
