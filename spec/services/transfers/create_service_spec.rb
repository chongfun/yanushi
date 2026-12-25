require "rails_helper"

RSpec.describe Transfers::CreateService, type: :service do
  let(:entity) { create(:entity) }
  let(:operating) { entity.default_operating_account }
  let(:escrow) { create(:account, :escrow_cash, entity: entity, name: "Tenant Escrow") }
  let(:card) { create(:account, :credit_card, entity: entity, name: "Chase Ink") }

  it "posts a balanced credit card payoff (Dr credit_card, Cr operating_cash)" do
    result = described_class.call(
      entity: entity,
      from_account: operating,
      to_account: card,
      amount: "450.25",
      occurred_on: Date.current,
      memo: "Monthly card payment",
      external_reference: "ACH-9001"
    )

    expect(result).to be_success
    transfer = result.value!.data[:transfer]
    entry = result.value!.data[:journal_entry]

    expect(transfer).to be_persisted
    expect(transfer).to be_posted
    expect(transfer.amount_cents).to eq(45_025)
    expect(entry.event_type).to eq("transfer_posted")

    debit_posting = entry.postings.find_by!(account: card)
    credit_posting = entry.postings.find_by!(account: operating)
    expect(debit_posting.amount_cents).to eq(45_025)
    expect(credit_posting.amount_cents).to eq(-45_025)
  end

  it "resolves accounts by id and rejects invalid inputs or closed periods" do
    res = described_class.call(
      entity: entity,
      from_account_id: operating.id,
      to_account_id: escrow.id,
      amount_cents: 10_000,
      occurred_on: Date.current
    )
    expect(res).to be_success

    missing_res = described_class.call(
      entity: entity,
      from_account_id: operating.id,
      to_account_id: 999_999,
      amount_cents: 10_000,
      occurred_on: Date.current
    )
    expect(missing_res).to be_failure
    expect(missing_res.failure.code).to eq(:invalid_input)

    entity.update!(books_closed_through: Date.new(2025, 12, 31))
    closed_res = described_class.call(
      entity: entity,
      from_account: operating,
      to_account: escrow,
      amount_cents: 10_000,
      occurred_on: Date.new(2025, 11, 15)
    )
    expect(closed_res).to be_failure
    expect(closed_res.failure.code).to eq(:period_closed)
  end

  it "rejects zero/negative amounts, invalid dates, missing entities/accounts, and identical accounts" do
    no_entity = described_class.call(
      entity: nil,
      from_account: operating,
      to_account: escrow,
      amount_cents: 10_000,
      occurred_on: Date.current
    )
    expect(no_entity).to be_failure
    expect(no_entity.failure.code).to eq(:invalid_input)

    blank_date = described_class.call(
      entity: entity,
      from_account: operating,
      to_account: escrow,
      amount_cents: 10_000,
      occurred_on: nil
    )
    expect(blank_date).to be_failure

    bad_date = described_class.call(
      entity: entity,
      from_account: operating,
      to_account: escrow,
      amount_cents: 10_000,
      occurred_on: "not-a-date"
    )
    expect(bad_date).to be_failure
    expect(bad_date.failure.code).to eq(:invalid_input)

    bad_from = described_class.call(
      entity: entity,
      from_account_id: 999_999,
      to_account: escrow,
      amount_cents: 10_000,
      occurred_on: Date.current
    )
    expect(bad_from).to be_failure
    expect(bad_from.failure.code).to eq(:invalid_input)

    missing_from = described_class.call(
      entity: entity,
      to_account: escrow,
      amount: 12.5,
      occurred_on: Date.current
    )
    expect(missing_from).to be_failure

    missing_to = described_class.call(
      entity: entity,
      from_account: operating,
      amount: 12.5,
      occurred_on: Date.current.to_s
    )
    expect(missing_to).to be_failure

    expect(described_class.call(
      entity: entity, from_account: operating, to_account: escrow,
      amount_cents: -100, occurred_on: Date.current
    ).failure.code).to eq(:invalid_amount)

    expect(described_class.call(
      entity: entity, from_account: operating, to_account: escrow,
      amount: "12.345", occurred_on: Date.current
    ).failure.code).to eq(:invalid_amount)

    expect(described_class.call(
      entity: entity, from_account: operating, to_account: escrow,
      occurred_on: Date.current
    ).failure.code).to eq(:invalid_amount)

    bad_amount = described_class.call(
      entity: entity,
      from_account: operating,
      to_account: escrow,
      amount: "0",
      occurred_on: Date.current
    )
    expect(bad_amount).to be_failure
    expect(bad_amount.failure.code).to eq(:invalid_amount)

    same_account = described_class.call(
      entity: entity,
      from_account: operating,
      to_account: operating,
      amount: "100.00",
      occurred_on: Date.current
    )
    expect(same_account).to be_failure
    expect(same_account.failure.code).to eq(:validation_error)
  end

  it "names the form field each failure is about" do
    base = { entity: entity, from_account_id: operating.id, to_account_id: escrow.id, amount: "10.00", occurred_on: "2026-03-01" }
    field_for = ->(changes) { described_class.call(**base, **changes).failure.field }

    expect(field_for.call({ occurred_on: "" })).to eq(:occurred_on)
    expect(field_for.call({ occurred_on: "not-a-date" })).to eq(:occurred_on)
    expect(field_for.call({ amount: "0" })).to eq(:amount)
    expect(field_for.call({ from_account_id: 999_999 })).to eq(:from_account_id)
    expect(field_for.call({ to_account_id: 999_999 })).to eq(:to_account_id)
    expect(field_for.call({ to_account_id: operating.id })).to eq(:to_account_id)
    expect(field_for.call({ entity: nil })).to be_nil

    # Drops the refused transfer the service built on this entity, which would fail its save.
    entity.reload.update!(books_closed_through: Date.new(2026, 3, 31))
    expect(field_for.call({})).to eq(:occurred_on)
  end

  it "names an account only when it is the one that can't be used" do
    transfer = -> { described_class.call(entity: entity, from_account: escrow, to_account: card, amount: "10.00", occurred_on: "2026-03-01").failure }

    escrow.update!(active: false)
    expect(transfer.call).to have_attributes(error: "From account must be active", field: :from_account_id)

    card.update!(active: false)
    expect(transfer.call).to have_attributes(error: "From account must be active and To account must be active", field: nil)
  end
end
