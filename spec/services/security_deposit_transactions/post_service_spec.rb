require "rails_helper"

RSpec.describe SecurityDepositTransactions::PostService do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:tenancy) { create(:tenancy, rentable_unit: create(:rentable_unit, property: property)) }
  let(:party) { create(:party, entity: entity) }
  let(:deposit) { create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000) }

  before { Accounting::ChartOfAccounts.ensure_for(entity) }

  def received_transaction(memo: nil)
    SecurityDepositTransactions::ReceiveService.call(
      security_deposit: deposit, party: party, amount_cents: 100_000, occurred_on: Date.current, memo: memo
    ).value!.data[:transaction]
  end

  def refunded_transaction
    SecurityDepositTransactions::RefundService.call(
      security_deposit: deposit, party: party, amount_cents: 30_000, occurred_on: Date.current
    ).value!.data[:transaction]
  end

  def applied_transaction
    charge = Charges::CreateFeeService.call(
      tenancy: tenancy, charge_kind: "late_fee", amount_cents: 5_000, charge_date: Date.current, due_on: Date.current, description: "Late fee"
    ).value!.data[:charge]
    SecurityDepositTransactions::ApplyService.call(
      security_deposit: deposit, charge: charge, amount_cents: 5_000, occurred_on: Date.current
    ).value!.data[:transaction]
  end

  def posted(transaction)
    entry = transaction.journal_entries.sole
    lines = entry.postings.includes(:account).map { |p| [ p.account.key || "cash", p.amount_cents, p.party_id ] }
    [ entry.event_type, entry.description, lines ]
  end

  it "posts each kind to its accounts, with the party on cash movements only" do
    cash = entity.default_operating_account.key || "cash"

    expect(posted(received_transaction)).to match([
      "deposit_received", "Security deposit received",
      contain_exactly([ cash, 100_000, party.id ], [ "security_deposits_held", -100_000, party.id ])
    ])
    expect(posted(refunded_transaction)).to match([
      "deposit_refunded", "Security deposit refund",
      contain_exactly([ "security_deposits_held", 30_000, party.id ], [ cash, -30_000, party.id ])
    ])
    expect(posted(applied_transaction)).to match([
      "deposit_applied", "Security deposit applied to Late fee",
      contain_exactly([ "security_deposits_held", 5_000, nil ], [ "tenant_receivable", -5_000, nil ])
    ])
  end

  it "prefers the memo as the entry description" do
    expect(received_transaction(memo: "Paid by check").journal_entries.sole.description).to eq("Paid by check")
  end

  it "rejects a kind it cannot post" do
    transaction = build(:security_deposit_transaction, security_deposit: deposit)
    allow(transaction).to receive(:transaction_kind).and_return("forfeited")

    expect(described_class.call(transaction: transaction).failure.code).to eq(:invalid_input)
  end
end
