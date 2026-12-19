require "rails_helper"

# Forgiveness and security deposit applications are both non-cash credits
# against one charge. These specs check that every service touching a charge
# respects active forgiveness.
RSpec.describe "Charge forgiveness guards" do
  let(:user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:party) { create(:party, entity: user) }
  let(:deposit) { create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000) }

  let(:charge) do
    Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "other",
      amount_cents: 10_000,
      charge_date: Date.new(2026, 11, 1),
      description: "Damage repair"
    ).value!.data[:charge]
  end

  before do
    Accounting::ChartOfAccounts.ensure_for(user)
    SecurityDepositTransactions::ReceiveService.call(security_deposit: deposit, party: party, amount_cents: 100_000, occurred_on: Date.new(2026, 1, 1))
  end

  def forgive(target, cents, on: Date.new(2026, 11, 5))
    ChargeWaivers::CreateService.call(charge: target, amount_cents: cents, occurred_on: on).value!.data[:waiver]
  end

  it "blocks correcting a charge with active forgiveness" do
    forgive(charge, 1_000)

    result = Charges::CorrectService.call(charge: charge.reload, amount_cents: 12_000)

    expect(result).to be_failure
    expect(result.failure.code).to eq(:active_waivers)
  end

  it "blocks correcting an expense whose reimbursement charge has active forgiveness" do
    expense = Expenses::CreateService.call(
      property: property,
      expense_kind: "utilities",
      paid_on: Date.new(2026, 11, 1),
      amount_cents: 30_000
    ).value!.data[:expense]
    reimbursement = Charges::CreateReimbursementService.call(
      expense: expense,
      tenancy: tenancy,
      amount_cents: 15_000,
      charge_date: Date.new(2026, 11, 1)
    ).value!.data[:charge]
    forgive(reimbursement, 500)

    result = Expenses::CorrectService.call(expense: expense, amount_cents: 35_000)

    expect(result).to be_failure
    expect(result.failure.code).to eq(:active_waivers)
  end

  it "limits deposit applications to what forgiveness has left of the charge" do
    forgive(charge, 9_000)

    over = SecurityDepositTransactions::ApplyService.call(security_deposit: deposit, charge: charge, amount_cents: 1_001, occurred_on: Date.new(2026, 11, 6))
    expect(over).to be_failure
    expect(over.failure.code).to eq(:exceeds_charge_capacity)

    exact = SecurityDepositTransactions::ApplyService.call(security_deposit: deposit, charge: charge, amount_cents: 1_000, occurred_on: Date.new(2026, 11, 6))
    expect(exact).to be_success
    expect(charge.remaining_credit_cents).to eq(0)
    expect(tenancy.balance_cents).to eq(0)
  end

  it "limits a corrected deposit application to what forgiveness has left of the charge" do
    application = SecurityDepositTransactions::ApplyService.call(
      security_deposit: deposit, charge: charge, amount_cents: 2_000, occurred_on: Date.new(2026, 11, 6)
    ).value!.data[:transaction]
    forgive(charge, 7_000, on: Date.new(2026, 11, 7))

    over = SecurityDepositTransactions::CorrectService.call(transaction: application, amount_cents: 3_001)
    expect(over).to be_failure
    expect(over.failure.code).to eq(:exceeds_charge_capacity)

    within = SecurityDepositTransactions::CorrectService.call(transaction: application.reload, amount_cents: 3_000)
    expect(within).to be_success
    expect(charge.remaining_credit_cents).to eq(0)
  end
end
