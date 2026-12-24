require "rails_helper"

RSpec.describe Accounting::EscrowCustodyQuery, type: :query do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:party) { create(:party, entity: entity) }
  let(:tenancy) do
    t = create(:tenancy, rentable_unit: unit)
    create(:tenancy_party, tenancy: t, party: party)
    t
  end
  let(:security_deposit) { tenancy.security_deposit || create(:security_deposit, tenancy: tenancy) }

  it "returns empty zeroes when no escrow accounts and no deposits liability account exist" do
    bare_entity = create(:entity)
    bare_entity.accounts.find_by(key: "security_deposits_held")&.delete
    res = described_class.call(entity: bare_entity)
    expect(res.has_escrow_accounts?).to be(false)
    expect(res.escrow_balance_cents).to eq(0)
    expect(res.security_deposits_held_cents).to eq(0)
    expect(res.difference_cents).to eq(0)
    expect(res.funded?).to be(true)
  end

  it "tracks zero-balance escrow accounts as well as funded vs shortfall states" do
    res = described_class.call(entity: entity)
    expect(res.has_escrow_accounts?).to be(false)
    expect(res.escrow_balance_cents).to eq(0)
    expect(res.security_deposits_held_cents).to eq(0)
    expect(res.difference_cents).to eq(0)
    expect(res.funded?).to be(true)

    escrow_unused = create(:account, :escrow_cash, entity: entity, name: "Idle Escrow")
    unused_res = described_class.call(entity: entity)
    expect(unused_res.has_escrow_accounts?).to be(true)
    expect(unused_res.escrow_balance_cents).to eq(0)
    escrow_unused.destroy!
  end

  it "tracks funded vs shortfall states across escrow deposits and transfers" do
    escrow = create(:account, :escrow_cash, entity: entity, name: "Tenant Escrow")
    operating = entity.default_operating_account

    recv = SecurityDepositTransactions::ReceiveService.call(
      security_deposit: security_deposit,
      party: party,
      payment_account: escrow,
      amount: "1500.00",
      occurred_on: Date.new(2026, 1, 10)
    )
    expect(recv).to be_success

    funded_res = described_class.call(entity: entity, as_of: Date.new(2026, 1, 15))
    expect(funded_res.has_escrow_accounts?).to be(true)
    expect(funded_res.escrow_balance_cents).to eq(150_000)
    expect(funded_res.security_deposits_held_cents).to eq(150_000)
    expect(funded_res.difference_cents).to eq(0)
    expect(funded_res.funded?).to be(true)

    # Receive an additional $500 deposit into operating checking instead of escrow -> $500 shortfall
    SecurityDepositTransactions::ReceiveService.call(
      security_deposit: security_deposit,
      party: party,
      payment_account: operating,
      amount: "500.00",
      occurred_on: Date.new(2026, 1, 20)
    )

    shortfall_res = described_class.call(entity: entity, as_of: Date.new(2026, 1, 25))
    expect(shortfall_res.escrow_balance_cents).to eq(150_000)
    expect(shortfall_res.security_deposits_held_cents).to eq(200_000)
    expect(shortfall_res.difference_cents).to eq(-50_000)
    expect(shortfall_res.funded?).to be(false)

    # Transferring $500 from operating to escrow restores full custody
    Transfers::CreateService.call(
      entity: entity,
      from_account: operating,
      to_account: escrow,
      amount: "500.00",
      occurred_on: Date.new(2026, 1, 26)
    )

    restored_res = described_class.call(entity: entity, as_of: Date.new(2026, 1, 31))
    expect(restored_res.difference_cents).to eq(0)
    expect(restored_res.funded?).to be(true)
  end


  it "counts escrow as fully funded when the entity has no deposits account" do
    escrow = create(:account, :escrow_cash, entity: entity)
    entity.accounts.find_by!(key: "security_deposits_held").delete
    Transfers::CreateService.call(
      entity: entity, from_account: entity.default_operating_account, to_account: escrow, amount_cents: 50_000, occurred_on: Date.new(2026, 1, 5)
    ).value!

    expect(described_class.call(entity: entity, as_of: Date.new(2026, 1, 31))).to have_attributes(
      escrow_balance_cents: 50_000,
      security_deposits_held_cents: 0,
      difference_cents: 50_000,
      funded?: true
    )
  end
end
