require "rails_helper"

RSpec.describe "Financial Accounts Payment Routing Edge Cases" do
  let(:entity) { create(:entity) }
  let(:other_entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:party) { create(:party, entity: entity) }
  let(:tenancy) do
    t = create(:tenancy, rentable_unit: unit)
    create(:tenancy_party, tenancy: t, party: party)
    t
  end
  let(:security_deposit) { tenancy.security_deposit || create(:security_deposit, tenancy: tenancy) }

  let(:checking) { create(:account, :operating_cash, entity: entity, name: "Operating Checking") }
  let(:escrow) { create(:account, :escrow_cash, entity: entity, name: "Tenant Escrow") }
  let(:card) { create(:account, :credit_card, entity: entity, name: "Landlord Card") }
  let(:inactive_cash) { create(:account, :operating_cash, entity: entity, active: false, name: "Closed Checking") }
  let(:system_expense) { entity.accounts.find_by!(key: "expense_repairs") }
  let(:other_cash) { create(:account, :operating_cash, entity: other_entity, name: "Foreign Checking") }

  describe Accounting::PostingBuilder do
    it "resolves account_id and rejects cross-entity or missing account_id" do
      specs = [
        Accounting::PostingSpec.new(account_id: checking.id, amount_cents: 5000),
        Accounting::PostingSpec.new(account_key: "expense_repairs", property: property, amount_cents: -5000)
      ]
      built = described_class.call(entity: entity, postings: specs)
      expect(built).to be_success

      foreign_res = described_class.call(entity: entity, postings: [
        Accounting::PostingSpec.new(account: other_cash, amount_cents: 5000),
        Accounting::PostingSpec.new(account: checking, amount_cents: -5000)
      ])
      expect(foreign_res).to be_failure

      missing_res = described_class.call(entity: entity, postings: [
        Accounting::PostingSpec.new(account_id: 999_999, amount_cents: 5000),
        Accounting::PostingSpec.new(account: checking, amount_cents: -5000)
      ])
      expect(missing_res).to be_failure
    end
  end

  describe "Model payment_account validations" do
    it "validates payment_account entity, subtype, and active status on Receipt, Expense, and SecurityDepositTransaction" do
      bad_r1 = build(:receipt, tenancy: tenancy, payer_party: party, payment_account: other_cash)
      expect(bad_r1).not_to be_valid
      expect(bad_r1.errors[:payment_account]).to include("must belong to the receipt entity")

      bad_r2 = build(:receipt, tenancy: tenancy, payer_party: party, payment_account: card)
      expect(bad_r2).not_to be_valid
      expect(bad_r2.errors[:payment_account]).to include("must be a cash or escrow bank account")

      bad_r3 = build(:receipt, tenancy: tenancy, payer_party: party, payment_account: inactive_cash)
      expect(bad_r3).not_to be_valid
      expect(bad_r3.errors[:payment_account]).to include("must be active")

      bad_e1 = build(:expense, property: property, payment_account: other_cash)
      expect(bad_e1).not_to be_valid
      expect(bad_e1.errors[:payment_account]).to include("must belong to the expense entity")

      bad_e2 = build(:expense, property: property, payment_account: system_expense)
      expect(bad_e2).not_to be_valid
      expect(bad_e2.errors[:payment_account]).to include("must be an operating cash, escrow, or credit card account")

      bad_e3 = build(:expense, property: property, payment_account: inactive_cash)
      expect(bad_e3).not_to be_valid
      expect(bad_e3.errors[:payment_account]).to include("must be active")

      charge = create(:charge, tenancy: tenancy)
      applied_with_acct = build(:security_deposit_transaction, security_deposit: security_deposit, transaction_kind: "applied", party: nil, charge: charge, payment_account: checking)
      expect(applied_with_acct).not_to be_valid
      expect(applied_with_acct.errors[:payment_account]).to include("must be blank for deposit application")

      bad_sd1 = build(:security_deposit_transaction, :received, security_deposit: security_deposit, party: party, payment_account: other_cash)
      expect(bad_sd1).not_to be_valid
      expect(bad_sd1.errors[:payment_account]).to include("must belong to this entity")

      bad_sd2 = build(:security_deposit_transaction, :received, security_deposit: security_deposit, party: party, payment_account: card)
      expect(bad_sd2).not_to be_valid
      expect(bad_sd2.errors[:payment_account]).to include("must be a cash or escrow bank account")

      bad_sd3 = build(:security_deposit_transaction, :refunded, security_deposit: security_deposit, party: party, payment_account: inactive_cash)
      expect(bad_sd3).not_to be_valid
      expect(bad_sd3.errors[:payment_account]).to include("must be active")
    end
  end

  describe "Receipts create and correct payment_account routing" do
    it "routes by account object, account_id, and rejects missing or cross-entity payment_account" do
      missing = Receipts::CreateService.call(
        tenancy: tenancy, payer_party: party, received_on: Date.current,
        payment_method: "ach", amount: "100.00", payment_account_id: 999_999
      )
      expect(missing).to be_failure

      created = Receipts::CreateService.call(
        tenancy: tenancy, payer_party: party, received_on: Date.current,
        payment_method: "ach", amount: 150, payment_account: checking
      )
      expect(created).to be_success
      receipt = created.value!.data[:receipt]

      expect(Receipts::CorrectService.call(receipt: receipt, payment_account_id: 999_999)).to be_failure
      expect(Receipts::CorrectService.call(receipt: receipt, payment_account: other_cash)).to be_failure

      cor_res = Receipts::CorrectService.call(receipt: receipt, payment_account: escrow, amount: 175.25)
      expect(cor_res).to be_success
      expect(cor_res.value!.data[:receipt].payment_account).to eq(escrow)
    end
  end

  describe "Expenses create and correct payment_account routing" do
    it "routes by account object, account_id, and rejects missing or cross-entity payment_account" do
      missing = Expenses::CreateService.call(
        property: property, expense_kind: "repairs", paid_on: Date.current,
        amount: "50.00", payment_account_id: 999_999
      )
      expect(missing).to be_failure

      created = Expenses::CreateService.call(
        property: property, expense_kind: "repairs", paid_on: Date.current,
        amount: "50.00", payment_account: card
      )
      expect(created).to be_success
      expense = created.value!.data[:expense]

      expect(Expenses::CorrectService.call(expense: expense, payment_account_id: 999_999)).to be_failure
      expect(Expenses::CorrectService.call(expense: expense, payment_account: other_cash)).to be_failure

      cor_obj = Expenses::CorrectService.call(expense: expense, payment_account: checking, amount: "60.00")
      expect(cor_obj).to be_success
      rep1 = cor_obj.value!.data[:replacement]
      expect(rep1.payment_account).to eq(checking)

      cor_id = Expenses::CorrectService.call(expense: rep1, payment_account_id: escrow.id, amount: "65.00")
      expect(cor_id).to be_success
      rep2 = cor_id.value!.data[:replacement]
      expect(rep2.payment_account).to eq(escrow)

      cor_same = Expenses::CorrectService.call(expense: rep2, payment_account: nil, payment_account_id: nil, amount: "70.00")
      expect(cor_same).to be_success
      expect(cor_same.value!.data[:replacement].payment_account).to eq(escrow)
    end
  end

  describe "SecurityDepositTransactions receive, refund, and correct payment_account routing" do
    it "handles payment_account objects, IDs, fallbacks, and errors across receive/refund/correct" do
      expect(SecurityDepositTransactions::ReceiveService.call(
        security_deposit: security_deposit, party: party, occurred_on: Date.current,
        amount: "500.00", payment_account_id: 999_999
      )).to be_failure

      expect(SecurityDepositTransactions::ReceiveService.call(
        security_deposit: security_deposit, party: party, occurred_on: Date.current,
        amount: "500.00", payment_account: other_cash
      )).to be_failure

      recv = SecurityDepositTransactions::ReceiveService.call(
        security_deposit: security_deposit, party_id: party.id, occurred_on: Date.current.to_s,
        amount: "500.00", payment_account_id: escrow.id
      )
      expect(recv).to be_success
      recv_txn = recv.value!.data[:transaction]
      expect(recv_txn.payment_account).to eq(escrow)

      expect(SecurityDepositTransactions::CorrectService.call(transaction: recv_txn, payment_account_id: 999_999)).to be_failure
      expect(SecurityDepositTransactions::CorrectService.call(transaction: recv_txn, payment_account: other_cash)).to be_failure

      cor_obj = SecurityDepositTransactions::CorrectService.call(transaction: recv_txn, payment_account: checking, amount: "525.00")
      expect(cor_obj).to be_success
      cor_txn1 = cor_obj.value!.data[:replacement]
      expect(cor_txn1.payment_account).to eq(checking)

      cor_id = SecurityDepositTransactions::CorrectService.call(transaction: cor_txn1, payment_account_id: escrow.id, amount: "550.00")
      expect(cor_id).to be_success
      cor_txn2 = cor_id.value!.data[:replacement]
      expect(cor_txn2.payment_account).to eq(escrow)

      cor_nil = SecurityDepositTransactions::CorrectService.call(transaction: cor_txn2, payment_account: nil, payment_account_id: nil, amount: "560.00")
      expect(cor_nil).to be_success
      expect(cor_nil.value!.data[:replacement].payment_account).to eq(escrow)

      expect(SecurityDepositTransactions::RefundService.call(
        security_deposit: security_deposit, party: party, occurred_on: Date.current,
        amount: "100.00", payment_account_id: 999_999
      )).to be_failure

      expect(SecurityDepositTransactions::RefundService.call(
        security_deposit: security_deposit, party: party, occurred_on: Date.current,
        amount: "100.00", payment_account: other_cash
      )).to be_failure

      refund_by_id = SecurityDepositTransactions::RefundService.call(
        security_deposit: security_deposit, party_id: party.id, occurred_on: Date.current,
        amount: "100.00", payment_account_id: escrow.id
      )
      expect(refund_by_id).to be_success
      expect(refund_by_id.value!.data[:transaction].payment_account).to eq(escrow)

      refund_by_obj = SecurityDepositTransactions::RefundService.call(
        security_deposit: security_deposit, party: party, occurred_on: Date.current,
        amount: "50.00", payment_account: checking
      )
      expect(refund_by_obj).to be_success
      expect(refund_by_obj.value!.data[:transaction].payment_account).to eq(checking)
    end
  end

  describe "Entity#default_operating_account when built-in cash is inactive" do
    it "prefers an active operating_cash account over escrow_cash, falls back to escrow_cash, and confirms imported receipts" do
      builtin_cash = entity.accounts.find_by!(key: "cash")
      builtin_cash.update!(active: false)

      escrow_first = create(:account, :escrow_cash, entity: entity, name: "Escrow First")
      operating_second = create(:account, :operating_cash, entity: entity, name: "Operating Second")

      expect(entity.default_operating_account).to eq(operating_second)

      doc = create(:source_document, entity: entity, status: "success")
      txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 120_000,
        occurred_on: Date.new(2026, 4, 1),
        payment_method: "zelle",
        external_reference: "FALLBACK-OP-1"
      )

      confirm_res = ImportedTransactions::ConfirmService.call(entity: entity, transaction: txn)
      expect(confirm_res).to be_success
      receipt = confirm_res.value!.data[:source]
      expect(receipt.payment_account).to eq(operating_second)

      operating_second.update!(active: false)
      checking.update!(active: false)
      expect(entity.default_operating_account).to eq(escrow_first)
    end
  end
end
