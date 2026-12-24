require "rails_helper"

# Rails swallows ActiveRecord::Rollback at the end of the transaction it leaves,
# so a service that stops there without a reason of its own still has to report
# a failure. Saying "recorded" when nothing was recorded would leave the books
# and the screen disagreeing.
RSpec.describe "Services whose posting is rolled back", type: :service do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1)) }
  let(:party) { create(:party, entity: entity) }
  let(:deposit) { create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000) }
  let(:escrow) { create(:account, :escrow_cash, entity: entity) }

  let(:charge) do
    Charges::CreateFeeService.call(
      tenancy: tenancy, amount_cents: 50_000, charge_date: Date.new(2026, 1, 2), description: "Late fee"
    ).value!.data[:charge]
  end
  let(:receipt) { Receipts::CreateService.call(**receipt_attributes).value!.data[:receipt] }
  let(:deposit_receipt) { SecurityDepositTransactions::ReceiveService.call(**deposit_attributes).value!.data[:transaction] }
  let(:transfer) { Transfers::CreateService.call(**transfer_attributes).value!.data[:transfer] }
  let(:asset) { CapitalAssets::CreateService.call(**asset_attributes).value!.data[:capital_asset] }

  let(:receipt_attributes) do
    { tenancy: tenancy, payer_party: party, amount_cents: 10_000, received_on: Date.new(2026, 1, 3), payment_method: "check" }
  end
  let(:deposit_attributes) do
    { security_deposit: deposit, party: party, amount_cents: 40_000, occurred_on: Date.new(2026, 1, 3) }
  end
  let(:transfer_attributes) do
    { entity: entity, from_account: entity.default_operating_account, to_account: escrow, amount_cents: 10_000, occurred_on: Date.new(2026, 1, 3) }
  end
  let(:asset_attributes) do
    { property: property, description: "Roof", asset_class: "land_improvement", placed_in_service_on: Date.new(2026, 1, 3), cost_cents: 500_000 }
  end

  def ledger_counts
    [ Charge, Receipt, SecurityDepositTransaction, Transfer, Expense, CapitalAsset, DepreciationEntry, JournalEntry, Posting ].map(&:count)
  end

  def expect_failure_with_nothing_recorded(code)
    before = ledger_counts
    result = yield

    expect(result).to be_failure
    expect(result.failure.code).to eq(code)
    expect(ledger_counts).to eq(before)
  end

  describe "recording something new" do
    before do
      # Everything the examples build on is recorded before posting stops working.
      charge
      deposit_receipt
      asset
      escrow
      allow(Accounting::PostEntryService).to receive(:call).and_raise(ActiveRecord::Rollback)
    end

    {
      "a receipt" => [ :creation_failed, -> { Receipts::CreateService.call(**receipt_attributes) } ],
      "a deposit payment" => [ :receipt_failed, -> { SecurityDepositTransactions::ReceiveService.call(**deposit_attributes) } ],
      "a deposit refund" => [ :refund_failed, -> { SecurityDepositTransactions::RefundService.call(**deposit_attributes) } ],
      "a deposit application" => [ :application_failed, -> {
        SecurityDepositTransactions::ApplyService.call(
          security_deposit: deposit, charge: charge, amount_cents: 10_000, occurred_on: Date.new(2026, 1, 4)
        )
      } ],
      "a transfer" => [ :creation_failed, -> { Transfers::CreateService.call(**transfer_attributes) } ],
      "an expense" => [ :posting_failed, -> {
        Expenses::CreateService.call(property: property, expense_kind: "repairs", amount_cents: 10_000, paid_on: Date.new(2026, 1, 3))
      } ],
      "a capital asset" => [ :posting_failed, -> { CapitalAssets::CreateService.call(**asset_attributes) } ],
      "a year of depreciation" => [ :posting_failed, -> {
        DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: 2026, amount_cents: 10_000, occurred_on: Date.new(2026, 1, 31))
      } ]
    }.each do |name, (code, record)|
      it "doesn't report #{name} as recorded" do
        expect_failure_with_nothing_recorded(code) { instance_exec(&record) }
      end
    end
  end

  describe "voiding or correcting something recorded" do
    {
      "a charge" => {
        void: ->(record) { Charges::VoidService.call(charge: record) },
        correct: ->(record) { Charges::CorrectService.call(charge: record, amount_cents: 40_000) }
      },
      "a receipt" => {
        void: ->(record) { Receipts::VoidService.call(receipt: record) },
        correct: ->(record) { Receipts::CorrectService.call(receipt: record, amount_cents: 9_000) }
      },
      "a deposit payment" => {
        void: ->(record) { SecurityDepositTransactions::VoidService.call(transaction: record) },
        correct: ->(record) { SecurityDepositTransactions::CorrectService.call(transaction: record, amount_cents: 30_000) }
      },
      "a transfer" => {
        void: ->(record) { Transfers::VoidService.call(transfer: record) },
        correct: ->(record) { Transfers::CorrectService.call(transfer: record, amount_cents: 9_000) }
      }
    }.each do |name, services|
      { void: :void_failed, correct: :correction_failed }.each do |action, code|
        it "leaves #{name} active when the #{action} is rolled back" do
          record = { "a charge" => charge, "a receipt" => receipt, "a deposit payment" => deposit_receipt, "a transfer" => transfer }.fetch(name)
          allow(Accounting::ReverseEntryService).to receive(:call).and_raise(ActiveRecord::Rollback)

          expect_failure_with_nothing_recorded(code) { services.fetch(action).call(record) }
          expect(record.reload).to be_active
        end
      end
    end

    it "leaves a capital asset active when its replacement is rolled back" do
      asset
      allow(CapitalAssets::CreateService).to receive(:call).and_raise(ActiveRecord::Rollback)

      expect_failure_with_nothing_recorded(:correction_failed) do
        CapitalAssets::CorrectService.call(capital_asset: asset, entity: entity, cost: "6000.00")
      end
      expect(asset.reload).not_to be_voided
    end
  end
end
