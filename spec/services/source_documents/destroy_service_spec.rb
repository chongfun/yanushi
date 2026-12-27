require "rails_helper"

RSpec.describe SourceDocuments::DestroyService do
  let(:user) { create(:entity) }
  let(:other_user) { create(:entity) }
  let(:source_document) { create(:source_document, entity: user) }

  describe "#call" do
    it "destroys document and cascades unconfirmed imported transactions" do
      txn = create(:imported_transaction, entity: user, source_document: source_document, status: "pending")

      expect(ImportedTransactions::InboxBroadcastService).to receive(:call).with(
        entity: user,
        deleted_document_id: source_document.id,
        deleted_transaction_ids: [ txn.id ]
      )

      expect {
        result = described_class.call(entity: user, document: source_document)
        expect(result).to be_success
      }.to change(SourceDocument, :count).by(-1)
       .and change(ImportedTransaction, :count).by(-1)
    end

    it "prevents deleting document when confirmed transactions exist" do
      create(:imported_transaction, :confirmed_receipt, entity: user, source_document: source_document)
      expect {
        result = described_class.call(entity: user, document: source_document)
        expect(result).to be_failure
        expect(result.failure.code).to eq(:immutable)
      }.to change(SourceDocument, :count).by(0)
    end

    it "rejects when document belongs to another user" do
      foreign_doc = create(:source_document, entity: other_user)
      result = described_class.call(entity: user, document: foreign_doc)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:not_found)
    end

    it "handles ActiveRecord::RecordNotDestroyed" do
      allow(source_document).to receive(:destroy!).and_raise(ActiveRecord::RecordNotDestroyed.new("Destroy error", source_document))
      result = described_class.call(entity: user, document: source_document)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:destroy_failed)
    end

    it "serializes concurrent document destroy vs transaction confirm", truncation: true do
      property = create(:property, entity: user)
      unit = create(:rentable_unit, property: property)
      party = create(:party, entity: user)
      tenancy = create(:tenancy, rentable_unit: unit, agreement_type: "month_to_month", commencement_date: Date.new(2025, 1, 1), termination_date: nil)
      create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant")

      txn = create(
        :imported_transaction,
        entity: user,
        source_document: source_document,
        transaction_kind: "tenant_receipt",
        status: "matched",
        matched_party: party,
        matched_tenancy: tenancy,
        amount_cents: 100_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle"
      )

      destroy_res = nil
      confirm_res = nil

      # Load both records before the threads start, the way each request
      # would before calling its service. Loading inside a thread races the
      # other thread: if the destroy commits first, the transaction is gone
      # and find raises before the confirm service can report :gone.
      document = SourceDocument.find(source_document.id)
      transaction = ImportedTransaction.find(txn.id)

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          destroy_res = described_class.call(entity: user, document: document)
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          confirm_res = ImportedTransactions::ConfirmService.call(entity: user, transaction: transaction)
        end
      end

      [ t1, t2 ].each(&:join)

      if confirm_res.success?
        # Confirm won: document destroy must fail because confirmed child exists
        expect(destroy_res).to be_failure
        expect(destroy_res.failure.code).to eq(:immutable)
        expect(SourceDocument.where(id: source_document.id).exists?).to be(true)
        expect(Receipt.count).to eq(1)
      else
        # Destroy won: document and transaction deleted, confirm failed
        expect(destroy_res).to be_success
        expect(confirm_res).to be_failure
        expect(SourceDocument.where(id: source_document.id).exists?).to be(false)
        expect(Receipt.count).to eq(0)
      end
    end
  end
end
