require "rails_helper"

RSpec.describe ImportedTransaction, type: :model do
  let(:user) { create(:entity) }
  let(:source_document) { create(:source_document, entity: user) }
  let(:party) { create(:party, entity: user) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }

  describe "validations and scopes" do
    it "is valid with valid attributes" do
      txn = build(:imported_transaction, entity: user, source_document: source_document)
      expect(txn).to be_valid
      expect(txn.accounting_entity).to eq(user)
    end

    it "validates positive amount_cents" do
      expect(build(:imported_transaction, entity: user, source_document: source_document, amount_cents: 0)).not_to be_valid
      expect(build(:imported_transaction, entity: user, source_document: source_document, amount_cents: -100)).not_to be_valid
      expect(build(:imported_transaction, entity: user, source_document: source_document, amount_cents: 50_000)).to be_valid
    end

    it "parses virtual amount to amount_cents" do
      txn = build(:imported_transaction, entity: user, source_document: source_document)
      txn.amount = "1500.50"
      expect(txn.amount_cents).to eq(150_050)
      expect(txn.amount).to eq(BigDecimal("1500.50"))

      txn.amount = "2500"
      expect(txn.amount_cents).to eq(250_000)

      txn.amount = ""
      expect(txn.amount_cents).to be_nil

      txn.amount = "invalid"
      expect(txn).not_to be_valid
      expect(txn.errors[:amount]).to include("is not a valid number")

      txn.amount = "10.555"
      expect(txn).not_to be_valid
      expect(txn.errors[:amount]).to include("cannot have fractional cents")

      txn.amount = "-5.00"
      expect(txn).not_to be_valid
      expect(txn.errors[:amount]).to include("must be greater than 0")
    end

    it "normalizes payment_method and external_reference" do
      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        payment_method: "  ZELLE  ",
        external_reference: "  REF123  "
      )
      expect(txn.payment_method).to eq("zelle")
      expect(txn.external_reference).to eq("REF123")

      txn2 = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        payment_method: nil,
        external_reference: ""
      )
      expect(txn2.payment_method).to be_nil
      expect(txn2.external_reference).to be_nil
    end

    it "filters reviewable scope" do
      t1 = create(:imported_transaction, entity: user, source_document: source_document, status: "pending")
      t2 = create(:imported_transaction, entity: user, source_document: source_document, status: "matched")
      t3 = create(:imported_transaction, entity: user, source_document: source_document, status: "unmatched")
      t4 = create(:imported_transaction, entity: user, source_document: source_document, status: "ambiguous")
      t5 = create(:imported_transaction, entity: user, source_document: source_document, status: "failed")
      t6 = create(:imported_transaction, :confirmed_receipt, entity: user, source_document: source_document)

      expect(described_class.reviewable).to contain_exactly(t2, t3, t4, t5)
      expect(described_class.confirmed).to contain_exactly(t6)
    end

    it "validates that source_document belongs to the same user" do
      other_user = create(:entity)
      other_document = create(:source_document, entity: other_user)

      txn = build(
        :imported_transaction,
        entity: user,
        source_document: other_document
      )

      expect(txn).not_to be_valid
      expect(txn.errors[:source_document]).to include("must belong to the same entity")
    end
  end

  describe "#confirmable?" do
    let(:security_deposit) { create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000) }

    it "is false for unknown transaction_kind" do
      txn = build(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "unknown",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.current,
        payment_method: "zelle"
      )
      expect(txn.confirmable?).to be(false)
    end

    it "is true for valid tenant_receipt" do
      txn = build(
        :imported_transaction,
        :tenant_receipt,
        entity: user,
        source_document: source_document,
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.current
      )
      expect(txn.confirmable?).to be(true)
    end

    it "is false for tenant_receipt missing payment_method" do
      txn = build(
        :imported_transaction,
        :tenant_receipt,
        entity: user,
        source_document: source_document,
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.current,
        payment_method: nil
      )
      expect(txn.confirmable?).to be(false)
    end

    it "is true for valid security_deposit with existing deposit aggregate" do
      security_deposit # ensure exists
      txn = build(
        :imported_transaction,
        :security_deposit,
        entity: user,
        source_document: source_document,
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.current
      )
      expect(txn.confirmable?).to be(true)
    end

    it "is false for security_deposit when tenancy has no security_deposit" do
      txn = build(
        :imported_transaction,
        :security_deposit,
        entity: user,
        source_document: source_document,
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.current
      )
      expect(txn.confirmable?).to be(false)
    end

    it "is false when already confirmed" do
      txn = build(:imported_transaction, :confirmed_receipt, entity: user, source_document: source_document)
      expect(txn.confirmable?).to be(false)
    end

    it "is false when matched_party or matched_tenancy is blank" do
      txn1 = build(:imported_transaction, :tenant_receipt, entity: user, source_document: source_document, matched_party: nil, matched_tenancy: tenancy)
      txn2 = build(:imported_transaction, :tenant_receipt, entity: user, source_document: source_document, matched_party: party, matched_tenancy: nil)
      expect(txn1.confirmable?).to be(false)
      expect(txn2.confirmable?).to be(false)
    end

    it "is false when amount_cents or occurred_on is missing" do
      txn1 = build(:imported_transaction, :tenant_receipt, entity: user, source_document: source_document, matched_party: party, matched_tenancy: tenancy, amount_cents: nil, occurred_on: Date.current)
      txn2 = build(:imported_transaction, :tenant_receipt, entity: user, source_document: source_document, matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, occurred_on: nil)
      expect(txn1.confirmable?).to be(false)
      expect(txn2.confirmable?).to be(false)
    end

    it "checks reviewable predicate" do
      expect(build(:imported_transaction, status: "matched")).to be_reviewable
      expect(build(:imported_transaction, status: "unmatched")).to be_reviewable
      expect(build(:imported_transaction, status: "ambiguous")).to be_reviewable
      expect(build(:imported_transaction, status: "failed")).to be_reviewable
      expect(build(:imported_transaction, status: "pending")).not_to be_reviewable
      expect(build(:imported_transaction, status: "confirmed")).not_to be_reviewable
    end

    it "accepts numeric values for amount=" do
      txn = build(:imported_transaction, entity: user, source_document: source_document)
      txn.amount = 125.50
      expect(txn.amount_cents).to eq(12550)
    end

    it "derives proposed alias prioritizing payer_name over payer_username" do
      party = create(:party, entity: user, display_name: "Jane Doe")
      txn1 = build(:imported_transaction, entity: user, matched_party: party, payer_name: "Jane D Doe", payer_username: "@janeddoe")
      expect(txn1.proposed_alias_for).to eq("Jane D Doe")

      txn2 = build(:imported_transaction, entity: user, matched_party: party, payer_name: "Jane Doe", payer_username: "@janedoe")
      expect(txn2.proposed_alias_for).to eq("@janedoe")

      txn3 = build(:imported_transaction, entity: user, matched_party: party, payer_name: "Jane Doe", payer_username: nil)
      expect(txn3.proposed_alias_for).to be_nil
    end
  end

  describe "confirmed_source consistency validation" do
    it "validates that confirmed status requires confirmed_source" do
      txn = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", confirmed_source: nil)
      expect(txn).not_to be_valid
      expect(txn.errors[:confirmed_source]).to include("must be present for confirmed transaction")
    end

    it "validates that unconfirmed status cannot have confirmed_source" do
      receipt = create(:receipt, tenancy: tenancy, payer_party: party, entity: user)
      txn = build(:imported_transaction, entity: user, source_document: source_document, status: "matched", confirmed_source: receipt)
      expect(txn).not_to be_valid
      expect(txn.errors[:confirmed_source]).to include("must be blank for unconfirmed transaction")
    end

    it "validates that tenant_receipt must reference Receipt" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
      dep_txn = create(:security_deposit_transaction, security_deposit: deposit, party: party, amount_cents: 100_000, occurred_on: Date.current)

      txn = build(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "confirmed",
        confirmed_source: dep_txn
      )
      expect(txn).not_to be_valid
      expect(txn.errors[:confirmed_source]).to include("must be a Receipt for tenant receipts")
    end

    it "validates that security_deposit must reference SecurityDepositTransaction" do
      receipt = create(:receipt, tenancy: tenancy, payer_party: party, entity: user)

      txn = build(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "security_deposit",
        status: "confirmed",
        confirmed_source: receipt
      )
      expect(txn).not_to be_valid
      expect(txn.errors[:confirmed_source]).to include("must be a SecurityDepositTransaction for security deposits")
    end

    it "validates that confirmed transaction cannot have unknown transaction_kind" do
      receipt = create(:receipt, tenancy: tenancy, payer_party: party, entity: user)
      txn = build(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "unknown",
        status: "confirmed",
        confirmed_source: receipt
      )
      expect(txn).not_to be_valid
      expect(txn.errors[:base]).to include("Unknown transaction kind cannot be confirmed")
    end

    it "rejects confirmed Receipt with nonexistent source ID" do
      txn = build(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "confirmed",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000
      )
      txn.confirmed_source_type = "Receipt"
      txn.confirmed_source_id = 999_999_999

      expect(txn).not_to be_valid
      expect(txn.errors[:confirmed_source]).to include("must reference an existing Receipt")
    end

    it "rejects confirmed SecurityDepositTransaction with nonexistent source ID" do
      txn = build(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "security_deposit",
        status: "confirmed",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000
      )
      txn.confirmed_source_type = "SecurityDepositTransaction"
      txn.confirmed_source_id = 999_999_999

      expect(txn).not_to be_valid
      expect(txn.errors[:confirmed_source]).to include("must reference an existing SecurityDepositTransaction")
    end

    it "validates that confirmed Receipt must match imported transaction user, tenancy, party, and amount" do
      other_user = create(:entity)
      other_party_for_other_user = create(:party, entity: other_user)
      other_prop_for_other_user = create(:property, entity: other_user)
      other_unit_for_other_user = create(:rentable_unit, property: other_prop_for_other_user)
      other_tenancy_for_other_user = create(:tenancy, rentable_unit: other_unit_for_other_user)

      other_party = create(:party, entity: user)
      other_unit = create(:rentable_unit, property: property)
      other_tenancy = create(:tenancy, rentable_unit: other_unit)

      # Mismatched user
      r_other_user = create(:receipt, tenancy: other_tenancy_for_other_user, payer_party: other_party_for_other_user, entity: other_user, amount_cents: 100_000)
      txn1 = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "tenant_receipt", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, confirmed_source: r_other_user)
      expect(txn1).not_to be_valid
      expect(txn1.errors[:confirmed_source]).to include("accounting entity must match imported transaction entity")

      # Mismatched tenancy
      r_other_tenancy = create(:receipt, tenancy: other_tenancy, payer_party: party, entity: user, amount_cents: 100_000)
      txn2 = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "tenant_receipt", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, confirmed_source: r_other_tenancy)
      expect(txn2).not_to be_valid
      expect(txn2.errors[:confirmed_source]).to include("tenancy must match matched tenancy")

      # Mismatched party
      r_other_party = create(:receipt, tenancy: tenancy, payer_party: other_party, entity: user, amount_cents: 100_000)
      txn3 = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "tenant_receipt", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, confirmed_source: r_other_party)
      expect(txn3).not_to be_valid
      expect(txn3.errors[:confirmed_source]).to include("payer party must match matched party")

      # Mismatched amount
      r_other_amount = create(:receipt, tenancy: tenancy, payer_party: party, entity: user, amount_cents: 50_000)
      txn4 = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "tenant_receipt", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, confirmed_source: r_other_amount)
      expect(txn4).not_to be_valid
      expect(txn4.errors[:confirmed_source]).to include("amount must match imported transaction amount")
    end

    it "validates that confirmed SecurityDepositTransaction must match imported transaction user, tenancy, party, amount, and kind" do
      other_party = create(:party, entity: user)
      other_unit = create(:rentable_unit, property: property)
      other_tenancy = create(:tenancy, rentable_unit: other_unit)
      other_user = create(:entity)
      other_prop = create(:property, entity: other_user)
      other_user_unit = create(:rentable_unit, property: other_prop)
      other_user_tenancy = create(:tenancy, rentable_unit: other_user_unit)
      other_user_party = create(:party, entity: other_user)

      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      other_deposit = create(:security_deposit, tenancy: other_tenancy, required_amount_cents: 200_000)
      other_user_deposit = create(:security_deposit, tenancy: other_user_tenancy, required_amount_cents: 200_000)

      # Mismatched user
      d_other_user = create(:security_deposit_transaction, security_deposit: other_user_deposit, party: other_user_party, amount_cents: 100_000, transaction_kind: "received", occurred_on: Date.current)
      txn1 = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "security_deposit", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, confirmed_source: d_other_user)
      expect(txn1).not_to be_valid
      expect(txn1.errors[:confirmed_source]).to include("accounting entity must match imported transaction entity")

      # Mismatched transaction_kind (e.g. refunded)
      d_refunded = create(:security_deposit_transaction, security_deposit: deposit, party: party, amount_cents: 100_000, transaction_kind: "refunded", occurred_on: Date.current)
      txn2 = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "security_deposit", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, confirmed_source: d_refunded)
      expect(txn2).not_to be_valid
      expect(txn2.errors[:confirmed_source]).to include("transaction kind must be received")

      # Mismatched tenancy
      d_other_tenancy = create(:security_deposit_transaction, security_deposit: other_deposit, party: party, amount_cents: 100_000, transaction_kind: "received", occurred_on: Date.current)
      txn3 = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "security_deposit", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, confirmed_source: d_other_tenancy)
      expect(txn3).not_to be_valid
      expect(txn3.errors[:confirmed_source]).to include("tenancy must match matched tenancy")

      # Mismatched party
      d_other_party = create(:security_deposit_transaction, security_deposit: deposit, party: other_party, amount_cents: 100_000, transaction_kind: "received", occurred_on: Date.current)
      txn4 = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "security_deposit", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, confirmed_source: d_other_party)
      expect(txn4).not_to be_valid
      expect(txn4.errors[:confirmed_source]).to include("party must match matched party")

      # Mismatched amount
      d_other_amount = create(:security_deposit_transaction, security_deposit: deposit, party: party, amount_cents: 50_000, transaction_kind: "received", occurred_on: Date.current)
      txn5 = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "security_deposit", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, confirmed_source: d_other_amount)
      expect(txn5).not_to be_valid
      expect(txn5.errors[:confirmed_source]).to include("amount must match imported transaction amount")
    end

    it "enforces DB check constraint: status == confirmed IFF confirmed_source present" do
      receipt = create(:receipt, tenancy: tenancy, payer_party: party, entity: user, amount_cents: 100_000)

      # 1. status = confirmed without confirmed_source
      expect {
        build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", confirmed_source: nil).save(validate: false)
      }.to raise_error(ActiveRecord::StatementInvalid)

      # 2. status != confirmed with confirmed_source present
      expect {
        build(:imported_transaction, entity: user, source_document: source_document, status: "matched", confirmed_source: receipt).save(validate: false)
      }.to raise_error(ActiveRecord::StatementInvalid)
    end

    it "rejects confirmed Receipt with wrong date, payment_method, or external_reference" do
      jan_receipt = create(:receipt, tenancy: tenancy, payer_party: party, entity: user, amount_cents: 200_000, received_on: Date.new(2026, 1, 1), payment_method: "zelle", external_reference: "JAN123")

      # Import is for February - same broad dimensions but wrong date
      txn_wrong_date = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "tenant_receipt", matched_party: party, matched_tenancy: tenancy, amount_cents: 200_000, occurred_on: Date.new(2026, 2, 1), payment_method: "zelle", external_reference: "JAN123", confirmed_source: jan_receipt)
      expect(txn_wrong_date).not_to be_valid
      expect(txn_wrong_date.errors[:confirmed_source]).to include("received date must match imported transaction date")

      # Wrong payment_method
      txn_wrong_method = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "tenant_receipt", matched_party: party, matched_tenancy: tenancy, amount_cents: 200_000, occurred_on: Date.new(2026, 1, 1), payment_method: "venmo", external_reference: "JAN123", confirmed_source: jan_receipt)
      expect(txn_wrong_method).not_to be_valid
      expect(txn_wrong_method.errors[:confirmed_source]).to include("payment method must match imported transaction payment method")

      # Wrong external_reference
      txn_wrong_ref = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "tenant_receipt", matched_party: party, matched_tenancy: tenancy, amount_cents: 200_000, occurred_on: Date.new(2026, 1, 1), payment_method: "zelle", external_reference: "FEB456", confirmed_source: jan_receipt)
      expect(txn_wrong_ref).not_to be_valid
      expect(txn_wrong_ref.errors[:confirmed_source]).to include("external reference must match imported transaction external reference")
    end

    it "rejects confirmed SecurityDepositTransaction with wrong date or external_reference" do
      other_unit = create(:rentable_unit, property: property)
      other_tenancy = create(:tenancy, rentable_unit: other_unit)
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)

      jan_deposit_txn = create(:security_deposit_transaction, security_deposit: deposit, party: party, amount_cents: 100_000, transaction_kind: "received", occurred_on: Date.new(2026, 1, 15), external_reference: "DEP-JAN")

      # Wrong date
      txn_wrong_date = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "security_deposit", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, occurred_on: Date.new(2026, 2, 15), external_reference: "DEP-JAN", confirmed_source: jan_deposit_txn)
      expect(txn_wrong_date).not_to be_valid
      expect(txn_wrong_date.errors[:confirmed_source]).to include("occurred date must match imported transaction date")

      # Wrong external_reference
      txn_wrong_ref = build(:imported_transaction, entity: user, source_document: source_document, status: "confirmed", transaction_kind: "security_deposit", matched_party: party, matched_tenancy: tenancy, amount_cents: 100_000, occurred_on: Date.new(2026, 1, 15), external_reference: "DEP-FEB", confirmed_source: jan_deposit_txn)
      expect(txn_wrong_ref).not_to be_valid
      expect(txn_wrong_ref.errors[:confirmed_source]).to include("external reference must match imported transaction external reference")
    end
  end

  describe "immutability and delete protection when confirmed" do
    let(:confirmed_txn) { create(:imported_transaction, :confirmed_receipt, entity: user, source_document: source_document) }

    it "prevents modification of fields after confirmed" do
      expect(confirmed_txn.update(amount_cents: 200_000)).to be(false)
      expect(confirmed_txn.errors[:base]).to include("Cannot modify a confirmed imported transaction")
    end

    it "prevents destroy once confirmed" do
      expect(confirmed_txn.destroy).to be(false)
      expect(confirmed_txn.errors[:base]).to include("Cannot delete a confirmed imported transaction")
      expect(described_class.exists?(confirmed_txn.id)).to be(true)
    end
  end

  describe "#possible_duplicates" do
    let(:statement) { create(:source_document, entity: user, attachment_filename: "statement.pdf") }
    let(:statement_again) { create(:source_document, entity: user, attachment_filename: "statement (1).pdf") }

    def p2p(document, **attrs)
      create(:imported_transaction, :unmatched, {
        entity: user,
        source_document: document,
        payment_method: "p2p",
        payer_name: "Sam Lopez",
        amount_cents: 100_000,
        occurred_on: Date.new(2026, 11, 3)
      }.merge(attrs))
    end

    it "finds the same payment imported from another document" do
      original = p2p(statement)
      again = p2p(statement_again, payer_name: "  SAM   lopez ")

      expect(again.possible_duplicates).to contain_exactly(original)
      expect(original.possible_duplicates).to contain_exactly(again)
    end

    it "matches on the tenant when the payer names differ" do
      original = p2p(statement, matched_party: party, payer_name: "Samuel Lopez")
      again = p2p(statement_again, matched_party: party)
      unnamed = p2p(create(:source_document, entity: user), matched_party: party, payer_name: nil)

      expect(again.possible_duplicates).to contain_exactly(original, unnamed)
      expect(unnamed.possible_duplicates).to contain_exactly(original, again)
    end

    it "includes payments already recorded" do
      recorded = create(:imported_transaction, :confirmed_receipt, entity: user, source_document: statement,
                        payer_name: "Sam Lopez", amount_cents: 100_000, occurred_on: Date.new(2026, 11, 3))
      again = p2p(statement_again, payment_method: "zelle")

      expect(again.possible_duplicates).to contain_exactly(recorded)
    end

    it "treats equal payments on one document as separate payments" do
      first = p2p(statement)
      p2p(statement)

      expect(first.possible_duplicates).to be_empty
    end

    it "ignores payments that differ in date, amount, method, payer, or owner" do
      again = p2p(statement_again)
      p2p(statement, occurred_on: Date.new(2026, 11, 4))
      p2p(statement, amount_cents: 99_963)
      p2p(statement, payment_method: "zelle")
      p2p(statement, payer_name: "Jane Doe")
      other_user = create(:entity)
      create(:imported_transaction, :unmatched, entity: other_user, payment_method: "p2p", payer_name: "Sam Lopez",
                                                amount_cents: 100_000, occurred_on: Date.new(2026, 11, 3))

      expect(again.possible_duplicates).to be_empty
    end

    it "finds nothing without an amount, a date, a payment method, or a payer" do
      p2p(statement)
      p2p(statement, payment_method: nil, status: "failed")
      p2p(statement, payment_method: "")

      expect(p2p(statement_again, amount_cents: nil, status: "failed").possible_duplicates).to be_empty
      expect(p2p(statement_again, occurred_on: nil, status: "failed").possible_duplicates).to be_empty
      expect(p2p(statement_again, payment_method: nil, status: "failed").possible_duplicates).to be_empty
      expect(p2p(statement_again, payment_method: "").possible_duplicates).to be_empty
      expect(p2p(statement_again, payer_name: nil).possible_duplicates).to be_empty
    end

    it "normalizes tabs and newlines in payer_name" do
      original = p2p(statement, payer_name: "Sam Lopez")
      again = p2p(statement_again, payer_name: "\tSAM\n  lopez\r\n")

      expect(again.possible_duplicates).to contain_exactly(original)
      expect(original.possible_duplicates).to contain_exactly(again)
    end

    it "does not match transactions assigned to different parties even with the same payer_name" do
      other_party = create(:party, entity: user, display_name: "Sam Lopez")
      for_party = p2p(statement, matched_party: party, payer_name: "Sam Lopez")
      for_other_party = p2p(statement_again, matched_party: other_party, payer_name: "Sam Lopez")
      unmatched = p2p(create(:source_document, entity: user), matched_party: nil, payer_name: "Sam Lopez")

      expect(for_party.possible_duplicates).to contain_exactly(unmatched)
      expect(for_other_party.possible_duplicates).to contain_exactly(unmatched)
      expect(unmatched.possible_duplicates).to contain_exactly(for_party, for_other_party)
    end
  end

  describe "generalized kinds and confirmed source validations (#188)" do
    let(:entity) { create(:entity) }
    let(:property) { create(:property, entity: entity) }
    let(:unit) { create(:rentable_unit, property: property) }
    let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1)) }
    let(:doc) { create(:source_document, entity: entity) }
    let(:checking) { create(:account, :operating_cash, entity: entity, name: "Checking") }
    let(:escrow) { create(:account, :escrow_cash, entity: entity, name: "Escrow") }

    it "checks confirmable? across expense, transfer, refund, and ignored kinds" do
      expect(build(:imported_transaction, entity: entity, source_document: doc, transaction_kind: "ignored").confirmable?).to be(true)

      exp = build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", transaction_kind: "expense", amount_cents: 5_000, occurred_on: Date.current, matched_property: property, suggested_expense_kind: "repairs")
      expect(exp.confirmable?).to be(true)
      exp.suggested_expense_kind = "invalid"
      expect(exp.confirmable?).to be(false)

      xfer = build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", transaction_kind: "transfer", amount_cents: 5_000, occurred_on: Date.current, payment_account: checking, counterparty_account: escrow)
      expect(xfer.confirmable?).to be(true)
      xfer.counterparty_account = checking
      expect(xfer.confirmable?).to be(false)

      refund = build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", transaction_kind: "security_deposit_refunded", amount_cents: 5_000, occurred_on: Date.current, matched_tenancy: tenancy)
      expect(refund.confirmable?).to be(false)
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
      expect(build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", transaction_kind: "security_deposit_refunded", amount_cents: 5_000, occurred_on: Date.current, matched_tenancy: tenancy).confirmable?).to be(true)

      dep_in = build(:imported_transaction, entity: entity, source_document: doc, direction: "inflow", transaction_kind: "security_deposit_received", amount_cents: 5_000, occurred_on: Date.current, matched_party: create(:party, entity: entity), matched_tenancy: tenancy)
      expect(dep_in.confirmable?).to be(true)

      # Direction & missing field guards in confirmable?
      expect(build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", transaction_kind: "tenant_receipt", amount_cents: 5_000, occurred_on: Date.current, matched_party: create(:party, entity: entity), matched_tenancy: tenancy, payment_method: "zelle").confirmable?).to be(false)
      expect(build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", transaction_kind: "security_deposit", amount_cents: 5_000, occurred_on: Date.current, matched_party: create(:party, entity: entity), matched_tenancy: tenancy).confirmable?).to be(false)
      expect(build(:imported_transaction, entity: entity, source_document: doc, direction: "inflow", transaction_kind: "security_deposit_refunded", amount_cents: 5_000, occurred_on: Date.current, matched_tenancy: tenancy).confirmable?).to be(false)
      expect(build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", transaction_kind: "security_deposit_refunded", amount_cents: 5_000, occurred_on: Date.current, matched_tenancy: nil).confirmable?).to be(false)
      expect(build(:imported_transaction, entity: entity, source_document: doc, direction: "inflow", transaction_kind: "expense", amount_cents: 5_000, occurred_on: Date.current, matched_property: property, suggested_expense_kind: "repairs").confirmable?).to be(false)
      expect(build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", transaction_kind: "expense", amount_cents: 5_000, occurred_on: Date.current, matched_property: nil, suggested_expense_kind: "repairs").confirmable?).to be(false)
    end

    it "validates confirmed_source consistency for Expense and Transfer" do
      expense = create(:expense, entity: entity, property: property, amount_cents: 12_000, paid_on: Date.new(2026, 4, 1))
      bad_exp_txn = build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "confirmed", transaction_kind: "expense", amount_cents: 99_999, occurred_on: Date.new(2026, 4, 1), confirmed_source: expense)
      expect(bad_exp_txn).not_to be_valid

      bad_type = build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "confirmed", transaction_kind: "expense", amount_cents: 12_000, occurred_on: Date.new(2026, 4, 1), confirmed_source: property)
      expect(bad_type).not_to be_valid

      xfer_rec = Transfers::CreateService.call(entity: entity, from_account: checking, to_account: escrow, occurred_on: Date.new(2026, 4, 2), amount_cents: 25_000).value!.data[:transfer]
      bad_xfer = build(:imported_transaction, entity: entity, source_document: doc, status: "confirmed", transaction_kind: "transfer", amount_cents: 10_000, occurred_on: Date.new(2026, 4, 2), confirmed_source: xfer_rec)
      expect(bad_xfer).not_to be_valid

      bad_xfer_type = build(:imported_transaction, entity: entity, source_document: doc, status: "confirmed", transaction_kind: "transfer", amount_cents: 25_000, occurred_on: Date.new(2026, 4, 2), confirmed_source: expense)
      expect(bad_xfer_type).not_to be_valid

      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
      tenant = create(:party, entity: entity)
      create(:tenancy_party, tenancy: tenancy, party: tenant, role: "tenant")
      SecurityDepositTransactions::ReceiveService.call(security_deposit: deposit, party: tenant, amount_cents: 100_000, occurred_on: Date.new(2026, 1, 1))
      refund_rec = SecurityDepositTransactions::RefundService.call(security_deposit: deposit, party: tenant, amount_cents: 50_000, occurred_on: Date.new(2026, 4, 3)).value!.data[:transaction]
      bad_refund = build(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "confirmed", transaction_kind: "security_deposit_refunded", matched_tenancy: tenancy, amount_cents: 10_000, occurred_on: Date.new(2026, 4, 3), confirmed_source: refund_rec)
      expect(bad_refund).not_to be_valid

      expect(build(:imported_transaction, entity: entity, source_document: doc).effective_payment_account_id).to eq(entity.default_operating_account&.id)
    end
  end

  describe "statement references and inbox allocations" do
    it "scopes statement references to the financial account but keeps receipt references entity-wide" do
      checking = create(:account, :operating_cash, entity: user, name: "Checking A")
      other = create(:account, :operating_cash, entity: user, name: "Checking B")
      create(:imported_transaction, entity: user, source_document: source_document, source: "ofx_upload", payment_method: "bank_transfer", external_reference: "FITID-1", payment_account: checking)

      expect(build(:imported_transaction, entity: user, source_document: source_document, source: "ofx_upload", payment_method: "bank_transfer", external_reference: "FITID-1", payment_account: other)).to be_valid
      expect(build(:imported_transaction, entity: user, source_document: source_document, source: "ofx_upload", payment_method: "bank_transfer", external_reference: "FITID-1", payment_account: checking)).not_to be_valid

      create(:imported_transaction, entity: user, source_document: source_document, source: "pdf_upload", payment_method: "zelle", external_reference: "ZELLE-1", payment_account: checking)
      expect(build(:imported_transaction, entity: user, source_document: source_document, source: "pdf_upload", payment_method: "zelle", external_reference: "ZELLE-1", payment_account: other)).not_to be_valid
    end

    it "clears a property and unit picked on an inbox row when they are deleted" do
      other_property = create(:property, entity: user)
      other_unit = create(:rentable_unit, property: other_property)
      txn = create(:imported_transaction, entity: user, source_document: source_document, direction: "outflow", transaction_kind: "expense", status: "unmatched", matched_property: other_property, matched_rentable_unit: other_unit)
      rule = create(:vendor_rule, entity: user, match_pattern: "corner store", property: other_property, rentable_unit: other_unit, expense_kind: "repairs")

      expect { other_unit.destroy! }.not_to raise_error
      expect(txn.reload.matched_rentable_unit_id).to be_nil
      expect(rule.reload.rentable_unit_id).to be_nil

      expect(other_property.destroy).to be_truthy
      expect(txn.reload.matched_property_id).to be_nil
      expect(rule.reload.property_id).to be_nil
    end
  end


  describe "a confirmed expense or transfer that differs from its bank row" do
    let(:other_entity) { create(:entity) }
    let(:date) { Date.new(2026, 4, 1) }

    def confirmed(kind, source, **attributes)
      build(
        :imported_transaction,
        entity: user, direction: "outflow", status: "confirmed", transaction_kind: kind,
        amount_cents: 12_000, occurred_on: date, confirmed_source: source, **attributes
      )
    end

    it "rejects an expense from another entity or with another date" do
      expense = create(:expense, entity: user, property: create(:property, entity: user), amount_cents: 12_000, paid_on: date)
      expect(confirmed("expense", expense)).to be_valid

      wrong_date = confirmed("expense", expense, occurred_on: date + 1)
      expect(wrong_date).not_to be_valid
      expect(wrong_date.errors[:confirmed_source]).to eq([ "paid date must match imported transaction date" ])

      foreign_expense = create(:expense, entity: other_entity, property: create(:property, entity: other_entity), amount_cents: 12_000, paid_on: date)
      foreign = confirmed("expense", foreign_expense)
      expect(foreign).not_to be_valid
      expect(foreign.errors[:confirmed_source]).to eq([ "accounting entity must match imported transaction entity" ])
    end

    it "rejects a transfer from another entity or with another date" do
      transfer = create(:transfer, entity: user, amount_cents: 12_000, occurred_on: date)
      expect(confirmed("transfer", transfer)).to be_valid

      wrong_date = confirmed("transfer", transfer, occurred_on: date + 1)
      expect(wrong_date).not_to be_valid
      expect(wrong_date.errors[:confirmed_source]).to eq([ "occurred date must match imported transaction date" ])

      foreign = confirmed("transfer", create(:transfer, entity: other_entity, amount_cents: 12_000, occurred_on: date))
      expect(foreign).not_to be_valid
      expect(foreign.errors[:confirmed_source]).to eq([ "accounting entity must match imported transaction entity" ])
    end
  end

  it "can't be confirmed as a deposit until it has a tenant and a tenancy" do
    tenancy = create(:tenancy, rentable_unit: create(:rentable_unit, property: create(:property, entity: user)))
    create(:security_deposit, tenancy: tenancy)
    deposit = build(
      :imported_transaction, :security_deposit,
      entity: user, direction: "inflow", amount_cents: 5_000, occurred_on: Date.current,
      matched_party: create(:party, entity: user), matched_tenancy: tenancy
    )
    expect(deposit).to be_confirmable

    deposit.matched_party = nil
    expect(deposit).not_to be_confirmable
  end

  it "reports a missing source document as a validation error" do
    transaction = build(:imported_transaction, entity: user, source_document: nil)

    expect(transaction).not_to be_valid
    expect(transaction.errors[:source_document]).to include("must exist")
  end
end
