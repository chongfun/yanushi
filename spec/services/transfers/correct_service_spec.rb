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
    expect(described_class.call(transfer: fresh2, from_account: "not_an_account").failure.code).to eq(:validation_error)

    missing_from = described_class.call(transfer: fresh2, from_account_id: 999_999)
    expect(missing_from).to be_failure
    expect(missing_from.failure.code).to eq(:validation_error)

    missing_to = described_class.call(transfer: fresh2, to_account_id: 999_999)
    expect(missing_to).to be_failure
    expect(missing_to.failure.code).to eq(:validation_error)

    foreign_from_id = described_class.call(transfer: fresh2, from_account_id: other_acct.id)
    expect(foreign_from_id).to be_failure
    expect(foreign_from_id.failure.code).to eq(:validation_error)

    foreign_to_id = described_class.call(transfer: fresh2, to_account_id: other_acct.id)
    expect(foreign_to_id).to be_failure
    expect(foreign_to_id.failure.code).to eq(:validation_error)
    expect(fresh2.reload).not_to be_voided
    expect(fresh2).not_to be_superseded

    by_ids = described_class.call(transfer: fresh2, from_account_id: escrow.id, to_account_id: card.id, amount: "65.00")
    expect(by_ids).to be_success
    fresh3 = by_ids.value!.data[:replacement]
    expect(fresh3.from_account).to eq(escrow)
    expect(fresh3.to_account).to eq(card)

    invalid_res = described_class.call(transfer: fresh3, from_account: operating, to_account: operating)
    expect(invalid_res).to be_failure
    expect(fresh3.reload).not_to be_voided

    # Idempotent vs conflicting superseded correction
    ok_cor = described_class.call(transfer: fresh3, amount_cents: 12_500, external_reference: "REF-1")
    expect(ok_cor).to be_success
    idem = described_class.call(transfer: fresh3.reload, amount_cents: 12_500, external_reference: "REF-1")
    expect(idem).to be_success
    mismatch = described_class.call(transfer: fresh3.reload, amount_cents: 13_000)
    expect(mismatch).to be_failure
    expect(mismatch.failure.code).to eq(:already_superseded)

    replacement = ok_cor.value!.data[:replacement]
    Transfers::VoidService.call(transfer: replacement, reason: "Voided")
    voided_res = described_class.call(transfer: replacement.reload, amount: "200.00")
    expect(voided_res).to be_failure
    expect(voided_res.failure.code).to eq(:already_voided)
  end

  it "names the form field each failure is about" do
    foreign = create(:entity).default_operating_account
    field_for = ->(changes) { described_class.call(transfer: transfer, **changes).failure.field }

    expect(field_for.call({ occurred_on: "bad-date" })).to eq(:occurred_on)
    expect(field_for.call({ amount: "0" })).to eq(:amount)
    expect(field_for.call({ from_account_id: 999_999 })).to eq(:from_account_id)
    expect(field_for.call({ from_account: foreign })).to eq(:from_account_id)
    expect(field_for.call({ to_account_id: 999_999 })).to eq(:to_account_id)
    expect(field_for.call({ to_account: foreign })).to eq(:to_account_id)
    expect(field_for.call({ from_account: card, to_account: card })).to eq(:to_account_id)
  end

  it "names the date only when the new date is the one in closed books" do
    closed_through = transfer.occurred_on - 1.day
    entity.update!(books_closed_through: closed_through)
    moved_back = described_class.call(transfer: transfer, occurred_on: closed_through)
    expect(moved_back.failure).to have_attributes(code: :period_closed, field: :occurred_on)

    entity.update!(books_closed_through: transfer.occurred_on)
    original_closed = described_class.call(transfer: transfer, occurred_on: transfer.occurred_on + 1.day)
    expect(original_closed.failure).to have_attributes(code: :period_closed, field: nil)
  end
end
