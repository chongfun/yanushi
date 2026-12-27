require "rails_helper"

RSpec.describe ImportedTransactions::ConfirmService do
  let(:user) { create(:entity) }
  let(:other_user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:party) { create(:party, entity: user, display_name: "Jane Doe") }
  let!(:tenancy) do
    t = create(:tenancy, rentable_unit: unit, agreement_type: "month_to_month", commencement_date: Date.new(2025, 1, 1), termination_date: nil)
    create(:tenancy_party, tenancy: t, party: party, role: "tenant")
    t
  end
  let(:source_document) { create(:source_document, entity: user, status: "success") }

  before do
    Accounting::ChartOfAccounts.ensure_for(user)
  end

  describe "#call for tenant_receipt" do
    let(:transaction) do
      create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle",
        external_reference: "ZEL123456",
        payer_name: "Jane D Doe"
      )
    end

    it "creates a Receipt, posts balanced Dr Cash / Cr AR journal entries, creates party aliases if requested, and updates transaction" do
      expect {
        result = described_class.call(entity: user, transaction: transaction, create_alias: true)
        expect(result).to be_success
        receipt = result.value!.data[:source]
        expect(receipt).to be_a(Receipt)
        expect(receipt.amount_cents).to eq(125_000)
        expect(receipt.received_on).to eq(Date.new(2026, 3, 24))
        expect(receipt.payment_method).to eq("zelle")
        expect(receipt.external_reference).to eq("ZEL123456")

        transaction.reload
        expect(transaction.status).to eq("confirmed")
        expect(transaction.confirmed_source).to eq(receipt)

        expect(party.party_aliases.where(alias_name: "Jane D Doe").exists?).to be(true)

        # Check ledger postings
        entries = JournalEntry.where(source: receipt)
        expect(entries.count).to eq(1)
        entry = entries.first
        expect(entry.postings.count).to eq(2)
        debit = entry.postings.find { |p| p.amount_cents.positive? }
        credit = entry.postings.find { |p| p.amount_cents.negative? }
        expect(debit.account.key).to eq("cash")
        expect(debit.amount_cents).to eq(125_000)
        expect(credit.account.key).to eq("tenant_receivable")
        expect(credit.amount_cents).to eq(-125_000)
      }.to change(Receipt, :count).by(1)
       .and change(JournalEntry, :count).by(1)
       .and change(Posting, :count).by(2)
       .and change(PartyAlias, :count).by(1)
    end

    it "is idempotent and returns existing receipt without double-posting when called multiple times" do
      first_result = described_class.call(entity: user, transaction: transaction)
      expect(first_result).to be_success
      first_receipt = first_result.value!.data[:source]

      expect {
        second_result = described_class.call(entity: user, transaction: transaction)
        expect(second_result).to be_success
        expect(second_result.value!.data[:source]).to eq(first_receipt)
      }.to change(Receipt, :count).by(0)
       .and change(JournalEntry, :count).by(0)
       .and change(Posting, :count).by(0)
    end

    it "handles domain failure during receipt creation" do
      allow(Receipts::CreateService).to receive(:call).and_return(
        ServiceResult.failure(error: "Future date invalid", code: :future_date)
      )

      result = described_class.call(entity: user, transaction: transaction)
      expect(result).to be_failure
      expect(result.failure.error).to eq("Future date invalid")
      expect(transaction.reload.status).to eq("matched")
    end

    it "atomically applies submitted params before confirming receipt" do
      unmatched_txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "unknown",
        status: "unmatched",
        amount_cents: 99_000,
        occurred_on: Date.new(2026, 3, 25)
      )

      result = described_class.call(
        entity: user,
        transaction: unmatched_txn,
        params: {
          transaction_kind: "tenant_receipt",
          matched_party_id: party.id,
          matched_tenancy_id: tenancy.id,
          payment_method: "check",
          external_reference: "CHK-999"
        }
      )

      expect(result).to be_success
      receipt = result.value!.data[:source]
      expect(receipt.payment_method).to eq("check")
      expect(receipt.external_reference).to eq("CHK-999")
      expect(receipt.amount_cents).to eq(99_000)

      unmatched_txn.reload
      expect(unmatched_txn.status).to eq("confirmed")
      expect(unmatched_txn.payment_method).to eq("check")
      expect(unmatched_txn.external_reference).to eq("CHK-999")
      expect(unmatched_txn.matched_party).to eq(party)
      expect(unmatched_txn.matched_tenancy).to eq(tenancy)
    end

    it "rolls back and leaves transaction unconfirmed when submitted params are invalid" do
      unmatched_txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "unknown",
        status: "unmatched",
        amount_cents: 99_000,
        occurred_on: Date.new(2026, 3, 25)
      )

      result = described_class.call(
        entity: user,
        transaction: unmatched_txn,
        params: {
          transaction_kind: "tenant_receipt",
          external_reference: "A" * 300 # Exceeds 255 chars validation
        }
      )

      expect(result).to be_failure
      expect(result.failure.code).to eq(:validation_error)
      expect(unmatched_txn.reload.status).to eq("unmatched")
      expect(Receipt.count).to eq(0)
    end
  end

  describe "#call for security_deposit" do
    let!(:security_deposit) do
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
    end

    let(:transaction) do
      create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "security_deposit",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle",
        external_reference: "DEP123456"
      )
    end

    it "creates a SecurityDepositTransaction(received), posts balanced Dr Cash / Cr Liability, and updates transaction" do
      expect {
        result = described_class.call(entity: user, transaction: transaction)
        expect(result).to be_success
        deposit_txn = result.value!.data[:source]
        expect(deposit_txn).to be_a(SecurityDepositTransaction)
        expect(deposit_txn.transaction_kind).to eq("received")
        expect(deposit_txn.amount_cents).to eq(100_000)
        expect(deposit_txn.occurred_on).to eq(Date.new(2026, 3, 24))
        expect(deposit_txn.external_reference).to eq("DEP123456")

        transaction.reload
        expect(transaction.status).to eq("confirmed")
        expect(transaction.confirmed_source).to eq(deposit_txn)

        # Check ledger postings
        entries = JournalEntry.where(source: deposit_txn)
        expect(entries.count).to eq(1)
        entry = entries.first
        expect(entry.postings.count).to eq(2)
        debit = entry.postings.find { |p| p.amount_cents.positive? }
        credit = entry.postings.find { |p| p.amount_cents.negative? }
        expect(debit.account.key).to eq("cash")
        expect(debit.amount_cents).to eq(100_000)
        expect(credit.account.key).to eq("security_deposits_held")
        expect(credit.amount_cents).to eq(-100_000)
      }.to change(SecurityDepositTransaction, :count).by(1)
       .and change(JournalEntry, :count).by(1)
       .and change(Posting, :count).by(2)
    end

    it "fails gracefully when tenancy lacks a security deposit requirement" do
      security_deposit.destroy!

      result = described_class.call(entity: user, transaction: transaction)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:not_confirmable)
      expect(transaction.reload.status).to eq("matched")
    end

    it "handles domain failure during deposit receive service" do
      allow(SecurityDepositTransactions::ReceiveService).to receive(:call).and_return(
        ServiceResult.failure(error: "Deposit limit exceeded", code: :limit_exceeded)
      )

      result = described_class.call(entity: user, transaction: transaction)
      expect(result).to be_failure
      expect(result.failure.error).to eq("Deposit limit exceeded")
      expect(transaction.reload.status).to eq("matched")
    end
  end

  describe "guards and edge cases" do
    it "rejects when transaction belongs to another user" do
      foreign_txn = create(:imported_transaction, entity: other_user)
      result = described_class.call(entity: user, transaction: foreign_txn)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:not_found)
    end

    it "rejects confirmation when transaction_kind is unknown" do
      unclassified_txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "unknown",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.new(2026, 3, 24)
      )
      result = described_class.call(entity: user, transaction: unclassified_txn)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:classification_required)
      expect(unclassified_txn.reload.status).to eq("matched")
    end

    it "handles confirmed state without confirmed_source" do
      corrupted_txn = create(:imported_transaction, :confirmed_receipt, entity: user, source_document: source_document)
      Receipt.where(id: corrupted_txn.confirmed_source_id).delete_all
      corrupted_txn.reload

      result = described_class.call(entity: user, transaction: corrupted_txn)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:confirmation_error)
    end

    it "rescues ActiveRecord::RecordNotUnique" do
      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle"
      )

      allow(Receipts::CreateService).to receive(:call).and_raise(ActiveRecord::RecordNotUnique.new("duplicate key"))

      result = described_class.call(entity: user, transaction: txn)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:duplicate)
    end

    it "rescues ActiveRecord::RecordInvalid" do
      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle"
      )

      allow(Receipts::CreateService).to receive(:call).and_raise(ActiveRecord::RecordInvalid.new(Receipt.new))

      result = described_class.call(entity: user, transaction: txn)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:validation_error)
    end

    it "rescues ActiveRecord::RecordNotFound from downstream services as :not_found" do
      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle"
      )

      allow(Receipts::CreateService).to receive(:call).and_raise(ActiveRecord::RecordNotFound.new("Party not found"))

      result = described_class.call(entity: user, transaction: txn)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:not_found)
      expect(result.failure.error).to eq("Party not found")
    end

    it "returns :gone when imported transaction is deleted from DB before lock acquisition" do
      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle"
      )

      ImportedTransaction.where(id: txn.id).delete_all

      result = described_class.call(entity: user, transaction: txn)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:gone)
      expect(result.failure.error).to include("not found")
    end

    it "returns :gone when the source document is deleted before lock acquisition" do
      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle"
      )
      stale = ImportedTransaction.find(txn.id)
      stale.source_document # loaded before the delete, as a request would have it

      expect(SourceDocuments::DestroyService.call(entity: user, document: SourceDocument.find(source_document.id))).to be_success

      result = described_class.call(entity: user, transaction: stale)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:gone)
      expect(result.failure.error).to eq("Imported transaction was not found.")
      expect(Receipt.count).to eq(0)
    end

    it "creates username alias when create_alias: true and payer_username is a candidate" do
      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "venmo",
        payer_name: "Jane Doe",
        payer_username: "@janedoe-venmo"
      )

      result = described_class.call(entity: user, transaction: txn, create_alias: true)
      expect(result).to be_success
      expect(party.party_aliases.where(alias_name: "@janedoe-venmo").exists?).to be(true)
    end

    it "creates only the proposed alias candidate when both payer_name and payer_username are candidates" do
      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "venmo",
        payer_name: "Jane D Doe",
        payer_username: "@janeddoe"
      )

      result = described_class.call(entity: user, transaction: txn, create_alias: true)
      expect(result).to be_success
      expect(party.party_aliases.where(alias_name: "Jane D Doe").exists?).to be(true)
      expect(party.party_aliases.where(alias_name: "@janeddoe").exists?).to be(false)
    end

    it "creates proposed alias for newly submitted party when payer is changed during confirmation" do
      party2 = create(:party, entity: user, display_name: "Robert Smith")
      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "venmo",
        payer_name: "Bob Smith",
        payer_username: "@bobsmith"
      )

      result = described_class.call(
        entity: user,
        transaction: txn,
        params: { matched_party_id: party2.id },
        create_alias: true,
        requested_alias: "Bob Smith"
      )

      expect(result).to be_success
      expect(party2.party_aliases.where(alias_name: "Bob Smith").exists?).to be(true)
      expect(party.party_aliases.where(alias_name: "Bob Smith").exists?).to be(false)
    end

    it "does not create alias if requested_alias does not match proposed alias for the selected party" do
      party2 = create(:party, entity: user, display_name: "Robert Smith")
      create(:party_alias, party: party2, alias_name: "Bob Smith") # Bob Smith already exists

      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "venmo",
        payer_name: "Bob Smith",
        payer_username: "@bobsmith"
      )

      # UI requested "Bob Smith", but party2 proposed_alias_for is "@bobsmith"
      result = described_class.call(
        entity: user,
        transaction: txn,
        params: { matched_party_id: party2.id },
        create_alias: true,
        requested_alias: "Stale Alias"
      )

      expect(result).to be_success
      expect(party2.party_aliases.where(alias_name: "@bobsmith").exists?).to be(false)
    end
  end

  describe "concurrency" do
    let(:transaction) do
      create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle",
        external_reference: "CONC123"
      )
    end

    it "serializes concurrent confirmations safely without duplicate receipts", truncation: true do
      threads = []
      results = Queue.new

      2.times do
        threads << Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            results.push(described_class.call(entity: user, transaction: ImportedTransaction.find(transaction.id)))
          end
        end
      end

      threads.each(&:join)

      collected = Array.new(2) { results.pop }
      expect(collected.all?(&:success?)).to be(true)
      receipt_ids = collected.map { |r| r.value!.data[:source].id }.uniq
      expect(receipt_ids.size).to eq(1)
      expect(Receipt.where(id: receipt_ids.first).count).to eq(1)
    end

    it "serializes concurrent confirm vs update to unknown", truncation: true do
      t1_res = nil
      t2_res = nil

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          t1_res = described_class.call(entity: user, transaction: ImportedTransaction.find(transaction.id))
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          t2_res = ImportedTransactions::UpdateService.call(
            entity: user,
            transaction: ImportedTransaction.find(transaction.id),
            params: { transaction_kind: "unknown" }
          )
        end
      end

      [ t1, t2 ].each(&:join)

      txn = transaction.reload
      if t1_res.success?
        # Confirm won: record is confirmed tenant_receipt with a Receipt
        expect(t2_res).to be_failure
        expect(t2_res.failure.code).to eq(:immutable)
        expect(txn.status).to eq("confirmed")
        expect(txn.transaction_kind).to eq("tenant_receipt")
        expect(txn.confirmed_source).to be_a(Receipt)
      else
        # Update won: record is unknown, confirm was rejected under lock
        expect(t2_res).to be_success
        expect(t1_res.failure.code).to eq(:classification_required)
        expect(txn.status).not_to eq("confirmed")
        expect(txn.transaction_kind).to eq("unknown")
        expect(txn.confirmed_source).to be_nil
        expect(SecurityDepositTransaction.count).to eq(0)
        expect(Receipt.count).to eq(0)
      end
    end

    it "serializes concurrent confirm vs update to security_deposit", truncation: true do
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      t1_res = nil
      t2_res = nil

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          t1_res = described_class.call(entity: user, transaction: ImportedTransaction.find(transaction.id))
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          t2_res = ImportedTransactions::UpdateService.call(
            entity: user,
            transaction: ImportedTransaction.find(transaction.id),
            params: { transaction_kind: "security_deposit" }
          )
        end
      end

      [ t1, t2 ].each(&:join)

      txn = transaction.reload
      expect(t1_res).to be_success
      if t2_res.success?
        # Update ran before lock: confirmation created a SecurityDepositTransaction
        expect(txn.status).to eq("confirmed")
        expect(txn.transaction_kind).to eq("security_deposit")
        expect(txn.confirmed_source).to be_a(SecurityDepositTransaction)
      else
        # Confirm ran before update: confirmation created a Receipt, update failed
        expect(t2_res.failure.code).to eq(:immutable)
        expect(txn.status).to eq("confirmed")
        expect(txn.transaction_kind).to eq("tenant_receipt")
        expect(txn.confirmed_source).to be_a(Receipt)
      end
    end

    it "serializes concurrent confirm vs clearing required tenancy", truncation: true do
      t1_res = nil
      t2_res = nil

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          t1_res = described_class.call(entity: user, transaction: ImportedTransaction.find(transaction.id))
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          t2_res = ImportedTransactions::UpdateService.call(
            entity: user,
            transaction: ImportedTransaction.find(transaction.id),
            params: { matched_tenancy_id: nil }
          )
        end
      end

      [ t1, t2 ].each(&:join)

      txn = transaction.reload
      if t1_res.success?
        # Confirm won: record is confirmed with Receipt
        expect(t2_res).to be_failure
        expect(t2_res.failure.code).to eq(:immutable)
        expect(txn.status).to eq("confirmed")
        expect(txn.confirmed_source).to be_a(Receipt)
      else
        # Update won: tenancy cleared, confirm failed with :not_confirmable
        expect(t2_res).to be_success
        expect(t1_res.failure.code).to eq(:not_confirmable)
        expect(txn.status).to eq("unmatched")
        expect(txn.matched_tenancy_id).to be_nil
        expect(Receipt.count).to eq(0)
      end
    end

    it "handles missing confirmed_source on already confirmed transaction" do
      allow(transaction).to receive(:confirmed?).and_return(true)
      allow(transaction).to receive(:confirmed_source).and_return(nil)
      res = described_class.call(entity: user, transaction: transaction)
      expect(res).to be_failure
      expect(res.failure.code).to eq(:confirmation_error)
    end

    it "rescues RecordNotUnique and RecordInvalid during confirmation" do
      allow(transaction).to receive(:save!).and_raise(ActiveRecord::RecordNotUnique, "Unique violation")
      res_dup = described_class.call(entity: user, transaction: transaction)
      expect(res_dup).to be_failure
      expect(res_dup.failure.code).to eq(:duplicate)

      txn2 = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle"
      )
      allow(txn2).to receive(:save!).and_raise(ActiveRecord::RecordInvalid.new(txn2))
      res_inv = described_class.call(entity: user, transaction: txn2)
      expect(res_inv).to be_failure
      expect(res_inv.failure.code).to eq(:validation_error)
    end

    it "rejects confirmation when submitted lock_version is stale" do
      # Transaction updated in another session, advancing lock_version
      transaction.update!(amount_cents: 150_000)
      expect(transaction.lock_version).to eq(1)

      res = described_class.call(
        entity: user,
        transaction: transaction,
        params: { lock_version: 0 }
      )

      expect(res).to be_failure
      expect(res.failure.code).to eq(:conflict)
      expect(res.failure.error).to include("updated in another session")
    end
  end

  context "cross-document confirmation and period-lock concurrency", truncation: true do
    it "confirms concurrent receipts from different source documents for the same entity without deadlocking" do
      doc_1 = create(:source_document, entity: user, status: "success")
      doc_2 = create(:source_document, entity: user, status: "success")
      txn_1 = create(
        :imported_transaction,
        entity: user,
        source_document: doc_1,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle",
        external_reference: "CONC-DOC-1"
      )
      txn_2 = create(
        :imported_transaction,
        entity: user,
        source_document: doc_2,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 25),
        payment_method: "zelle",
        external_reference: "CONC-DOC-2"
      )
      initial_revision = user.reload.inbox_revision

      ready = Queue.new
      release = Queue.new

      allow_any_instance_of(Entity).to receive(:increment_inbox_revision!).and_wrap_original do |original, *args|
        if Thread.current[:sync_before_revision_increment]
          ready.push(true)
          release.pop
        end
        original.call(*args)
      end

      res_1 = nil
      res_2 = nil

      t1 = Thread.new do
        Thread.current[:sync_before_revision_increment] = true
        ActiveRecord::Base.connection_pool.with_connection do
          res_1 = described_class.call(entity: Entity.find(user.id), transaction: ImportedTransaction.find(txn_1.id))
        end
      end

      t2 = Thread.new do
        Thread.current[:sync_before_revision_increment] = true
        ActiveRecord::Base.connection_pool.with_connection do
          res_2 = described_class.call(entity: Entity.find(user.id), transaction: ImportedTransaction.find(txn_2.id))
        end
      end

      begin
        2.times { ready.pop }
      ensure
        2.times { release.push(true) }
      end

      [ t1, t2 ].each(&:join)

      expect(res_1).to be_success
      expect(res_2).to be_success
      expect(txn_1.reload.status).to eq("confirmed")
      expect(txn_2.reload.status).to eq("confirmed")
      expect(txn_1.confirmed_source_id).not_to eq(txn_2.confirmed_source_id)
      expect(Receipt.count).to eq(2)
      expect(JournalEntry.count).to eq(2)
      expect(user.reload.inbox_revision).to eq(initial_revision + 2)
    end

    it "serializes concurrent confirmation and ClosePeriodService cleanly" do
      actor = create(:user)
      doc_1 = create(:source_document, entity: user, status: "success")
      txn_1 = create(
        :imported_transaction,
        entity: user,
        source_document: doc_1,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.new(2025, 12, 31),
        payment_method: "zelle",
        external_reference: "CONC-CLOSE-1"
      )
      initial_revision = user.reload.inbox_revision

      confirm_ready = Queue.new
      release_confirm = Queue.new
      close_started = Queue.new
      close_finished = false

      allow_any_instance_of(Entity).to receive(:increment_inbox_revision!).and_wrap_original do |original, *args|
        if Thread.current[:hold_confirm_before_revision_increment]
          confirm_ready.push(true)
          release_confirm.pop
        end
        original.call(*args)
      end

      confirm_result = nil
      close_result = nil

      t1 = Thread.new do
        Thread.current[:hold_confirm_before_revision_increment] = true
        ActiveRecord::Base.connection_pool.with_connection do
          confirm_result = described_class.call(entity: Entity.find(user.id), transaction: ImportedTransaction.find(txn_1.id))
        end
      end

      t2 = Thread.new do
        confirm_ready.pop
        close_started.push(true)
        ActiveRecord::Base.connection_pool.with_connection do
          close_result = Accounting::ClosePeriodService.call(
            entity: Entity.find(user.id),
            closed_through: Date.new(2025, 12, 31),
            performed_by: actor
          )
          close_finished = true
        end
      end

      begin
        close_started.pop
        sleep 0.15
        expect(close_finished).to be(false)
      ensure
        release_confirm.push(true)
      end

      [ t1, t2 ].each(&:join)

      expect(confirm_result).to be_success
      expect(close_result).to be_success
      expect(txn_1.reload.status).to eq("confirmed")
      expect(user.reload.books_closed_through).to eq(Date.new(2025, 12, 31))
      expect(user.inbox_revision).to eq(initial_revision + 1)
    end
  end

  describe "expanded transaction kinds (#188)" do
    let(:entity) { create(:entity) }
    let(:property) { create(:property, entity: entity) }
    let(:unit) { create(:rentable_unit, property: property) }
    let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1)) }
    let(:tenant) { create(:party, entity: entity) }
    let(:doc) { create(:source_document, entity: entity, document_type: "csv_statement", status: "success") }
    let(:checking) { create(:account, :operating_cash, entity: entity, name: "Operating Checking") }
    let(:savings) { create(:account, :escrow_cash, entity: entity, name: "Escrow Account") }

    before do
      create(:tenancy_party, tenancy: tenancy, party: tenant, role: "tenant")
    end

    it "confirms an outflow as an Expense and saves a VendorRule when requested" do
      txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        source: "csv_upload",
        direction: "outflow",
        status: "unmatched",
        transaction_kind: "unknown",
        payment_account: checking,
        vendor_name: "ACME PLUMBING",
        description: "Pipe leak repair",
        amount_cents: 45_000,
        occurred_on: Date.new(2026, 4, 10),
        payment_method: "bank_transfer"
      )

      result = described_class.call(
        entity: entity,
        transaction: txn,
        params: {
          transaction_kind: "expense",
          matched_property_id: property.id,
          matched_rentable_unit_id: unit.id,
          suggested_expense_kind: "repairs"
        },
        create_vendor_rule: true,
        vendor_rule_pattern: "acme plumbing"
      )

      expect(result).to be_success
      expense = result.value!.data[:confirmed_source]
      expect(expense).to be_a(Expense)
      expect(expense.amount_cents).to eq(45_000)
      expect(expense.expense_kind).to eq("repairs")
      expect(expense.payment_account).to eq(checking)
      expect(txn.reload).to be_confirmed
      expect(entity.vendor_rules.find_by(match_pattern: "acme plumbing")&.property).to eq(property)
    end

    it "confirms an outflow as a SecurityDepositTransaction refund" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit,
        party: tenant,
        amount_cents: 200_000,
        occurred_on: Date.new(2026, 1, 5)
      )

      txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        source: "csv_upload",
        direction: "outflow",
        status: "unmatched",
        transaction_kind: "security_deposit_refunded",
        matched_tenancy: tenancy,
        matched_party: tenant,
        payment_account: checking,
        amount_cents: 150_000,
        occurred_on: Date.new(2026, 4, 15),
        payment_method: "bank_transfer",
        description: "Deposit refund"
      )

      result = described_class.call(entity: entity, transaction: txn)
      expect(result).to be_success
      refund = result.value!.data[:confirmed_source]
      expect(refund).to be_a(SecurityDepositTransaction)
      expect(refund.transaction_kind).to eq("refunded")
      expect(refund.amount_cents).to eq(150_000)
      expect(txn.reload).to be_confirmed
    end

    it "posts a deposit with no chosen account to the escrow account, not the operating account" do
      checking
      savings
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)

      receive_txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        source: "csv_upload",
        direction: "inflow",
        status: "matched",
        transaction_kind: "security_deposit_received",
        matched_tenancy: tenancy,
        matched_party: tenant,
        amount_cents: 200_000,
        occurred_on: Date.new(2026, 1, 5),
        description: "Deposit"
      )

      result = described_class.call(entity: entity, transaction: receive_txn)
      expect(result).to be_success
      received = result.value!.data[:confirmed_source]
      expect(received.payment_account).to eq(entity.default_escrow_account)
      expect(received.payment_account.account_subtype).to eq("escrow_cash")

      refund_txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        source: "csv_upload",
        direction: "outflow",
        status: "matched",
        transaction_kind: "security_deposit_refunded",
        matched_tenancy: tenancy,
        matched_party: tenant,
        amount_cents: 50_000,
        occurred_on: Date.new(2026, 4, 15),
        description: "Deposit refund"
      )

      refund_result = described_class.call(entity: entity, transaction: refund_txn)
      expect(refund_result).to be_success
      expect(refund_result.value!.data[:confirmed_source].payment_account).to eq(entity.default_escrow_account)
    end

    it "rejects an expense whose selected unit belongs to a different property" do
      other_property = create(:property, entity: entity)
      other_unit = create(:rentable_unit, property: other_property)

      txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        source: "csv_upload",
        direction: "outflow",
        status: "unmatched",
        transaction_kind: "unknown",
        payment_account: checking,
        vendor_name: "ACME PLUMBING",
        amount_cents: 12_000,
        occurred_on: Date.new(2026, 4, 10)
      )

      result = described_class.call(
        entity: entity,
        transaction: txn,
        params: {
          transaction_kind: "expense",
          matched_property_id: property.id,
          matched_rentable_unit_id: other_unit.id,
          suggested_expense_kind: "repairs"
        }
      )

      expect(result).to be_failure
      expect(result.failure.code).to eq(:validation_error)
      expect(txn.reload).not_to be_confirmed
      expect(Expense.count).to eq(0)
    end

    it "confirms receipts from two accounts that share a bank reference" do
      second_checking = create(:account, :operating_cash, entity: entity, name: "Second Checking")
      txns = [ checking, second_checking ].each_with_index.map do |account, i|
        create(
          :imported_transaction,
          entity: entity,
          source_document: doc,
          source: "ofx_upload",
          direction: "inflow",
          status: "matched",
          transaction_kind: "tenant_receipt",
          matched_tenancy: tenancy,
          matched_party: tenant,
          payment_account: account,
          amount_cents: 100_000 + i,
          occurred_on: Date.new(2026, 4, 3),
          payment_method: "bank_transfer",
          external_reference: "FITID-SHARED"
        )
      end

      results = txns.map { |txn| described_class.call(entity: entity, transaction: txn) }
      expect(results).to all(be_success)
      expect(results.map { |r| r.value!.data[:confirmed_source].payment_account }).to eq([ checking, second_checking ])
    end

    it "confirms a transfer outflow and inflow respecting account direction" do
      out_txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        source: "csv_upload",
        direction: "outflow",
        status: "matched",
        transaction_kind: "transfer",
        payment_account: checking,
        counterparty_account: savings,
        amount_cents: 50_000,
        occurred_on: Date.new(2026, 4, 11),
        description: "Fund escrow"
      )

      res = described_class.call(entity: entity, transaction: out_txn)
      expect(res).to be_success
      transfer = res.value!.data[:confirmed_source]
      expect(transfer).to be_a(Transfer)
      expect(transfer.from_account).to eq(checking)
      expect(transfer.to_account).to eq(savings)

      in_txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        source: "ofx_upload",
        direction: "inflow",
        status: "matched",
        transaction_kind: "transfer",
        payment_account: checking,
        counterparty_account: savings,
        amount_cents: 25_000,
        occurred_on: Date.new(2026, 4, 12),
        description: "Sweep back"
      )

      res2 = described_class.call(entity: entity, transaction: in_txn)
      expect(res2).to be_success
      t2 = res2.value!.data[:confirmed_source]
      expect(t2.from_account).to eq(savings)
      expect(t2.to_account).to eq(checking)
    end

    it "dismisses an imported transaction as ignored without creating a ledger source" do
      txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        source: "csv_upload",
        direction: "outflow",
        status: "unmatched",
        transaction_kind: "unknown",
        amount_cents: 1_299,
        occurred_on: Date.new(2026, 4, 14),
        vendor_name: "PERSONAL COFFEE"
      )

      result = described_class.call(entity: entity, transaction: txn, params: { transaction_kind: "ignored" })
      expect(result).to be_success
      expect(result.value!.data[:confirmed_source]).to be_nil
      txn.reload
      expect(txn.ignored_status?).to be(true)
      expect(txn.ignored?).to be(true)
      expect(txn.dismissed_at).to be_present
      expect(txn.reviewable?).to be(false)
    end

    it "fails cleanly on missing security deposit for refund and validates transfer accounts" do
      txn = create(
        :imported_transaction,
        entity: entity,
        source_document: doc,
        source: "csv_upload",
        direction: "outflow",
        status: "unmatched",
        transaction_kind: "security_deposit_refunded",
        matched_tenancy: tenancy,
        matched_party: tenant,
        amount_cents: 50_000,
        occurred_on: Date.new(2026, 4, 15)
      )

      expect(described_class.call(entity: entity, transaction: txn).failure.code).to eq(:not_confirmable)
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
      allow(tenancy).to receive(:security_deposit).and_return(nil)

      # Direct call fails downstream if security_deposit missing despite precheck
      txn.update_columns(payment_account_id: checking.id)
      res = described_class.call(entity: entity, transaction: txn)
      expect(res).to be_failure

      # UpdateService recomputes matched status for expense & transfer
      exp_txn = create(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "unmatched", transaction_kind: "expense", amount_cents: 5_000, occurred_on: Date.new(2026, 4, 15))
      upd = ImportedTransactions::UpdateService.call(
        entity: entity,
        transaction: exp_txn,
        params: { matched_property_id: property.id, suggested_expense_kind: "repairs" }
      )
      expect(upd).to be_success
      expect(exp_txn.reload).to be_matched

      # Downstream failure propagation for expense and transfer
      allow(Expenses::CreateService).to receive(:call).and_return(ServiceResult.failure(error: "Closed period", code: :period_closed))
      expect(described_class.call(entity: entity, transaction: exp_txn).failure.code).to eq(:period_closed)

      xfer_txn = create(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "unmatched", transaction_kind: "transfer", payment_account: checking, counterparty_account: savings, amount_cents: 5_000, occurred_on: Date.new(2026, 4, 15))
      allow(Transfers::CreateService).to receive(:call).and_return(ServiceResult.failure(error: "Transfer error", code: :validation_error))
      expect(described_class.call(entity: entity, transaction: xfer_txn, params: { transaction_kind: "transfer", payment_account_id: checking.id, counterparty_account_id: savings.id }).failure.code).to eq(:validation_error)

      # Direct ConfirmService match transition for security_deposit_refunded
      refund_txn = create(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "unmatched", transaction_kind: "unknown", amount_cents: 5_000, occurred_on: Date.new(2026, 4, 15))
      allow(SecurityDepositTransactions::RefundService).to receive(:call).and_return(ServiceResult.failure(error: "Insufficient deposit", code: :validation_error))
      expect(described_class.call(entity: entity, transaction: refund_txn, params: { transaction_kind: "security_deposit_refunded", matched_tenancy_id: tenancy.id }).failure.code).to eq(:validation_error)

      # Vendor rule saved automatically using transaction vendor_name when vendor_rule_pattern is omitted
      allow(Expenses::CreateService).to receive(:call).and_call_original
      rule_txn = create(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "unmatched", transaction_kind: "unknown", vendor_name: "ROTO ROOTER", amount_cents: 8_000, occurred_on: Date.new(2026, 4, 16))
      expect(
        described_class.call(
          entity: entity,
          transaction: rule_txn,
          params: { transaction_kind: "expense", matched_property_id: property.id, suggested_expense_kind: "repairs" },
          create_vendor_rule: true
        )
      ).to be_success
      expect(entity.vendor_rules.find_by(match_pattern: "roto rooter")).to be_present

      # Invalid transfer & missing entity checks
      bad_xfer = create(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "unmatched", transaction_kind: "transfer", payment_account: checking, counterparty_account: checking, amount_cents: 5_000, occurred_on: Date.new(2026, 4, 15))
      expect(described_class.call(entity: entity, transaction: bad_xfer).failure.code).to eq(:not_confirmable)

      # Unrelated entity returns :not_found, unknown returns :classification_required
      expect(described_class.call(entity: create(:entity), transaction: bad_xfer).failure.code).to eq(:not_found)
      unknown_txn = create(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "unmatched", transaction_kind: "unknown", amount_cents: 5_000, occurred_on: Date.new(2026, 4, 15))
      expect(described_class.call(entity: entity, transaction: unknown_txn).failure.code).to eq(:classification_required)

      # UpdateService also marks matched for transfer & security_deposit_refunded
      xfer_upd = create(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "unmatched", transaction_kind: "transfer", amount_cents: 5_000, occurred_on: Date.new(2026, 4, 15))
      expect(ImportedTransactions::UpdateService.call(entity: entity, transaction: xfer_upd, params: { payment_account_id: checking.id, counterparty_account_id: savings.id })).to be_success
      expect(xfer_upd.reload).to be_matched

      ref_upd = create(:imported_transaction, entity: entity, source_document: doc, direction: "outflow", status: "unmatched", transaction_kind: "security_deposit_refunded", amount_cents: 5_000, occurred_on: Date.new(2026, 4, 15))
      expect(ImportedTransactions::UpdateService.call(entity: entity, transaction: ref_upd, params: { matched_tenancy_id: tenancy.id })).to be_success
      expect(ref_upd.reload).to be_matched
    end


    describe "saving a vendor rule" do
      def confirm_expense(description:, vendor_name: nil, **options)
        transaction = create(
          :imported_transaction, :unmatched,
          entity: entity, source_document: doc, direction: "outflow", vendor_name: vendor_name, description: description
        )
        described_class.call(
          entity: entity,
          transaction: transaction,
          params: { transaction_kind: "expense", matched_property_id: property.id, suggested_expense_kind: "repairs" },
          create_vendor_rule: true,
          **options
        )
      end

      it "records the expense but saves no rule when there is no text to match on" do
        expect {
          expect(confirm_expense(description: nil)).to be_success
        }.to change(Expense, :count).by(1).and change(VendorRule, :count).by(0)
      end

      it "matches on the description when the row has no vendor, and keeps the vendor the rule already had" do
        create(:vendor_rule, entity: entity, match_pattern: "corner store", vendor_name: "Corner Store", expense_kind: "supplies")

        expect(confirm_expense(description: "Corner  Store")).to be_success

        expect(entity.vendor_rules.sole).to have_attributes(vendor_name: "Corner Store", expense_kind: "repairs", property: property)
      end
    end

    it "doesn't save an alias the tenant already answers to" do
      transaction = create(
        :imported_transaction, :tenant_receipt, :matched,
        entity: entity, source_document: doc, direction: "inflow", matched_party: tenant, matched_tenancy: tenancy, payer_name: tenant.display_name
      )

      expect {
        expect(described_class.call(entity: entity, transaction: transaction, create_alias: true)).to be_success
      }.not_to change(PartyAlias, :count)
    end
  end
end
