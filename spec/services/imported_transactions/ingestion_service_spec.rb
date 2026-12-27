require "rails_helper"

RSpec.describe ImportedTransactions::IngestionService do
  let(:user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:party) { create(:party, entity: user, display_name: "Jane Doe") }
  let!(:tenancy) do
    t = create(:tenancy, rentable_unit: unit, agreement_type: "month_to_month", commencement_date: Date.new(2025, 1, 1), termination_date: nil)
    create(:tenancy_party, tenancy: t, party: party, role: "tenant")
    t
  end

  def create_pdf_io(text, pages: 1)
    doc = HexaPDF::Document.new
    pages.times do
      page = doc.pages.add
      canvas = page.canvas
      canvas.font("Helvetica", size: 10)
      y = 700
      text.split("\n").each do |line|
        canvas.text(line, at: [ 50, y ])
        y -= 15
      end
    end
    io = StringIO.new
    doc.write(io)
    io.rewind
    io
  end

  describe "#call" do
    it "ingests a single Zelle receipt with amount_cents and defaults kind to unknown without posting to ledger" do
      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number 123456789
      TEXT

      io = create_pdf_io(pdf_text)

      expect {
        result = described_class.call(entity: user, pdf_path_or_io: io)
        expect(result).to be_success
        txns = result.value!.data[:imported_transactions]
        expect(txns.size).to eq(1)

        txn = txns.first
        expect(txn.entity).to eq(user)
        expect(txn.transaction_kind).to eq("unknown")
        expect(txn.status).to eq("matched")
        expect(txn.amount_cents).to eq(125_000)
        expect(txn.occurred_on).to eq(Date.new(2026, 3, 24))
        expect(txn.payment_method).to eq("zelle")
        expect(txn.external_reference).to eq("123456789")
        expect(txn.matched_party).to eq(party)
        expect(txn.matched_tenancy).to eq(tenancy)
      }.to change(SourceDocument, :count).by(1)
       .and change(ImportedTransaction, :count).by(1)
       .and change(JournalEntry, :count).by(0)
       .and change(Posting, :count).by(0)
    end

    it "ingests from an existing persisted SourceDocument record" do
      pdf_path = Rails.root.join("spec/fixtures/files/receipts/202604 Zelle.pdf")
      pdf_bytes = File.binread(pdf_path)

      doc = create(
        :source_document,
        entity: user,
        attachment_file: pdf_bytes,
        attachment_filename: "202604 Zelle.pdf",
        attachment_content_type: "application/pdf",
        status: "processing"
      )

      result = described_class.call(entity: user, pdf_path_or_io: doc)
      expect(result).to be_success
      doc.reload
      expect(doc.status).to eq("success")
    end

    it "rejects ingesting a SourceDocument that belongs to another user" do
      other_user = create(:entity)
      pdf_path = Rails.root.join("spec/fixtures/files/receipts/202604 Zelle.pdf")
      pdf_bytes = File.binread(pdf_path)

      other_doc = create(
        :source_document,
        entity: other_user,
        attachment_file: pdf_bytes,
        attachment_filename: "202604 Zelle.pdf",
        attachment_content_type: "application/pdf",
        status: "processing"
      )

      result = described_class.call(entity: user, pdf_path_or_io: other_doc)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:not_found)
      expect(other_doc.reload.status).to eq("processing")
      expect(ImportedTransaction.count).to eq(0)
    end

    it "ingests from a file path string" do
      pdf_path = Rails.root.join("spec/fixtures/files/receipts/202604 Zelle.pdf").to_s
      result = described_class.call(entity: user, pdf_path_or_io: pdf_path)
      expect(result).to be_success
    end

    it "ingests from a Pathname and names the document after the file" do
      pdf_path = Rails.root.join("spec/fixtures/files/receipts/202604 Zelle.pdf")
      result = described_class.call(entity: user, pdf_path_or_io: pdf_path)
      expect(result).to be_success
      expect(result.value!.data[:source_document].attachment_filename).to eq("202604 Zelle.pdf")
    end

    it "ingests a Venmo receipt" do
      pdf_text = <<~TEXT
        Transaction details
        Jane Doe
        Received from @janedoe-123
        Amount: $1,400.00
        Date: Mar 1, 2026, 6:41 PM
        Transaction ID 987654321
      TEXT

      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_success
      txns = result.value!.data[:imported_transactions]
      expect(txns.first.payment_method).to eq("venmo")
      expect(txns.first.matched_party).to eq(party)
      expect(txns.first.external_reference).to eq("987654321")
    end

    it "marks status as ambiguous when multiple active tenancies match the party on occurred_on" do
      unit2 = create(:rentable_unit, property: property)
      t2 = create(:tenancy, rentable_unit: unit2, agreement_type: "month_to_month", commencement_date: Date.new(2025, 1, 1), termination_date: nil)
      create(:tenancy_party, tenancy: t2, party: party, role: "tenant")

      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number 123456789
      TEXT

      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_success
      txn = result.value!.data[:imported_transactions].first
      expect(txn.status).to eq("ambiguous")
      expect(txn.matched_tenancy).to be_nil
    end

    it "skips duplicate candidate creation if external identity already exists" do
      create(
        :imported_transaction,
        entity: user,
        source: "pdf_upload",
        payment_method: "zelle",
        external_reference: "123456789",
        status: "pending"
      )

      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number 123456789
      TEXT

      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_success
      expect(result.value!.data[:imported_transactions]).to be_empty
    end

    it "retains unmatched Chase statement transactions as reviewable unmatched candidates rather than dropping them" do
      pdf_text = <<~TEXT
        CHASE TOTAL CHECKING
        March 18, 2026 through April 16, 2026
        TRANSACTION DETAIL
        03/24     Zelle Payment From Jane Doe Pncaa0Yqh12Q                            1,250.00        2,850.00
        04/01     Oak Vly Com Bnk  P2P        Unregistered Person Web ID: 9988776655   1,000.00        3,850.00
      TEXT

      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_success
      txns = result.value!.data[:imported_transactions]
      expect(txns.size).to eq(2)

      matched_txn = txns.find { |t| t.payer_name == "Jane Doe" }
      expect(matched_txn.status).to eq("matched")
      expect(matched_txn.matched_party).to eq(party)
      expect(matched_txn.transaction_kind).to eq("unknown")

      unmatched_txn = txns.find { |t| t.payer_name == "Unregistered Person" }
      expect(unmatched_txn.status).to eq("unmatched")
      expect(unmatched_txn.matched_party).to be_nil
      expect(unmatched_txn.transaction_kind).to eq("unknown")
      expect(unmatched_txn.amount_cents).to eq(100_000)
    end

    it "fails when Chase statement contains no transaction lines" do
      pdf_text = <<~TEXT
        CHASE TOTAL CHECKING
        March 18, 2026 through April 16, 2026
        TRANSACTION DETAIL
      TEXT

      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:no_transactions_found)
    end

    it "creates a failed imported transaction when parser returns failure on a single receipt" do
      allow_any_instance_of(ImportedTransactions::Parsers::Zelle).to receive(:parse).and_return(
        ImportedTransactions::IngestionResult.failure(error_message: "Corrupted PDF segment")
      )

      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number 123456789
      TEXT

      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_success
      txn = result.value!.data[:imported_transactions].first
      expect(txn.status).to eq("failed")
      expect(txn.error_message).to eq("Corrupted PDF segment")
    end

    it "rejects unrecognized document formats" do
      pdf_text = "Random invoice without recognizable layout"
      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:unrecognized_format)
    end

    it "rejects multi-page non-statement receipts" do
      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number 123456789
      TEXT
      io = create_pdf_io(pdf_text, pages: 2)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:unsupported_pages)
    end

    it "classifies multi-page Chase statements whose TRANSACTION DETAIL starts after page 1 even if page 1 mentions Zelle" do
      doc = HexaPDF::Document.new
      page1 = doc.pages.add
      c1 = page1.canvas
      c1.font("Helvetica", size: 10)
      c1.text("CHASE TOTAL CHECKING", at: [ 50, 700 ])
      c1.text("March 18, 2026 through April 16, 2026", at: [ 50, 685 ])
      c1.text("Send money quickly with Zelle.", at: [ 50, 670 ])

      page2 = doc.pages.add
      c2 = page2.canvas
      c2.font("Helvetica", size: 10)
      c2.text("TRANSACTION DETAIL", at: [ 50, 700 ])
      c2.text("03/24     Zelle Payment From Jane Doe Pncaa0Yqh12Q   1,250.00   2,850.00", at: [ 50, 685 ])

      io = StringIO.new
      doc.write(io)
      io.rewind

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_success
      source_doc = result.value!.data[:source_document]
      expect(source_doc.document_type).to eq("chase_statement")
      expect(result.value!.data[:imported_transactions].size).to eq(1)
    end

    it "rejects PDFs exceeding MAX_PDF_PAGES without extracting page text" do
      stub_const("#{described_class}::MAX_PDF_PAGES", 2)
      io = create_pdf_io("Page text", pages: 3)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:too_many_pages)
      doc = SourceDocument.order(:id).last
      expect(doc.status).to eq("failed")
      expect(doc.error_message).to include("maximum of 2 pages")
      expect(ImportedTransaction.count).to eq(0)
    end

    it "rejects PDFs whose extracted text exceeds MAX_EXTRACTED_TEXT_BYTES" do
      stub_const("#{described_class}::MAX_EXTRACTED_TEXT_BYTES", 20)
      io = create_pdf_io("A" * 100, pages: 1)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:document_too_large)
      doc = SourceDocument.order(:id).last
      expect(doc.status).to eq("failed")
      expect(doc.error_message).to include("maximum allowed size")
      expect(ImportedTransaction.count).to eq(0)
    end

    it "rejects statements exceeding MAX_PARSED_TRANSACTIONS" do
      stub_const("#{described_class}::MAX_PARSED_TRANSACTIONS", 2)
      csv = StringIO.new(<<~CSV)
        Date,Description,Amount
        2026-04-01,Vendor A,-10.00
        2026-04-02,Vendor B,-20.00
        2026-04-03,Vendor C,-30.00
      CSV
      csv.define_singleton_method(:original_filename) { "many_rows.csv" }

      result = described_class.call(entity: user, pdf_path_or_io: csv)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:too_many_transactions)
      doc = SourceDocument.order(:id).last
      expect(doc.status).to eq("failed")
      expect(doc.error_message).to include("maximum of 2 transactions")
      expect(ImportedTransaction.count).to eq(0)
    end

    it "ingests all 3 distinct Chase P2P credits sharing the same Web ID" do
      pdf_text = <<~TEXT
        CHASE TOTAL CHECKING
        July 01, 2026 through July 31, 2026
        TRANSACTION DETAIL
        DATE     DESCRIPTION                                                                       AMOUNT          BALANCE
        07/02     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     300.00        1,300.00
        07/15     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     200.00        1,500.00
        07/18     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                   1,100.00        2,600.00
      TEXT
      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_success
      txns = result.value!.data[:imported_transactions]
      expect(txns.size).to eq(3)

      expect(txns[0].amount_cents).to eq(30_000)
      expect(txns[0].occurred_on).to eq(Date.new(2026, 7, 2))
      expect(txns[0].external_reference).to be_nil
      expect(txns[0].status).to eq("matched")

      expect(txns[1].amount_cents).to eq(20_000)
      expect(txns[1].occurred_on).to eq(Date.new(2026, 7, 15))
      expect(txns[1].external_reference).to be_nil
      expect(txns[1].status).to eq("matched")

      expect(txns[2].amount_cents).to eq(110_000)
      expect(txns[2].occurred_on).to eq(Date.new(2026, 7, 18))
      expect(txns[2].external_reference).to be_nil
      expect(txns[2].status).to eq("matched")
    end

    it "safely handles concurrent duplicate upload without failing the document", truncation: true do
      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number RACE123456
      TEXT

      pdf_bytes1 = create_pdf_io("#{pdf_text}\nDoc 1").read
      pdf_bytes2 = create_pdf_io("#{pdf_text}\nDoc 2").read

      doc1 = create(:source_document, entity: user, attachment_file: pdf_bytes1, attachment_filename: "r1.pdf", status: "processing")
      doc2 = create(:source_document, entity: user, attachment_file: pdf_bytes2, attachment_filename: "r2.pdf", status: "processing")

      res1 = nil
      res2 = nil

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          res1 = described_class.call(entity: user, pdf_path_or_io: doc1)
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          res2 = described_class.call(entity: user, pdf_path_or_io: doc2)
        end
      end

      [ t1, t2 ].each(&:join)

      expect(res1).to be_success
      expect(res2).to be_success

      expect(doc1.reload.status).to eq("success")
      expect(doc2.reload.status).to eq("success")

      expect(ImportedTransaction.where(entity: user, external_reference: "RACE123456").count).to eq(1)
    end

    it "re-raises unexpected validation errors during candidate save" do
      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number ERR123456
      TEXT
      io = create_pdf_io(pdf_text)

      allow_any_instance_of(ImportedTransaction).to receive(:save!).and_wrap_original do |m, *args|
        txn = m.receiver
        txn.errors.add(:base, "Database corrupted")
        raise ActiveRecord::RecordInvalid.new(txn)
      end

      expect {
        described_class.call(entity: user, pdf_path_or_io: io)
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "ignores failed line parse results in Chase statement without creating failed transaction candidate" do
      allow_any_instance_of(ImportedTransactions::Parsers::ChaseStatement).to receive(:parse).and_return([
        ImportedTransactions::IngestionResult.failure(error_message: "Corrupted line")
      ])

      pdf_text = <<~TEXT
        CHASE TOTAL CHECKING
        March 18, 2026 through April 16, 2026
        TRANSACTION DETAIL
      TEXT
      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:no_transactions_found)
      expect(ImportedTransaction.count).to eq(0)
    end

    it "keeps ambiguous party match status when multiple active tenancies exist" do
      create(:party, entity: user, display_name: "Jane Doe") # creates ambiguous party resolution
      unit2 = create(:rentable_unit, property: property)
      tenancy2 = create(:tenancy, rentable_unit: unit2, commencement_date: Date.new(2025, 1, 1))
      create(:tenancy_party, tenancy: tenancy2, party: party, role: "tenant")

      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number AMB123
      TEXT
      io = create_pdf_io(pdf_text)

      result = described_class.call(entity: user, pdf_path_or_io: io)
      expect(result).to be_success
      txn = result.value!.data[:imported_transactions].first
      expect(txn.status).to eq("ambiguous")
    end

    it "returns existing candidates when same SourceDocument is processed twice sequentially" do
      pdf_text = <<~TEXT
        CHASE TOTAL CHECKING
        July 01, 2026 through July 31, 2026
        TRANSACTION DETAIL
        DATE     DESCRIPTION                                                                       AMOUNT          BALANCE
        07/02     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     300.00        1,300.00
        07/15     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     200.00        1,500.00
      TEXT

      pdf_bytes = create_pdf_io(pdf_text).read

      doc = create(:source_document, entity: user, attachment_file: pdf_bytes, attachment_filename: "chase.pdf", status: "processing")

      res1 = described_class.call(entity: user, pdf_path_or_io: doc)
      expect(res1).to be_success
      expect(res1.value!.data[:imported_transactions].size).to eq(2)
      expect(doc.reload.status).to eq("success")

      # Second processing of the same document returns existing candidates
      res2 = described_class.call(entity: user, pdf_path_or_io: doc)
      expect(res2).to be_success
      expect(res2.value!.data[:imported_transactions].size).to eq(2)

      # No duplicate candidates created
      expect(doc.imported_transactions.count).to eq(2)
    end

    it "creates only one candidate set when same SourceDocument is processed concurrently", truncation: true do
      pdf_text = <<~TEXT
        CHASE TOTAL CHECKING
        July 01, 2026 through July 31, 2026
        TRANSACTION DETAIL
        DATE     DESCRIPTION                                                                       AMOUNT          BALANCE
        07/02     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     300.00        1,300.00
        07/15     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     200.00        1,500.00
      TEXT

      pdf_bytes = create_pdf_io(pdf_text).read

      doc = create(:source_document, entity: user, attachment_file: pdf_bytes, attachment_filename: "chase.pdf", status: "processing")

      res1 = nil
      res2 = nil

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          res1 = described_class.call(entity: user, pdf_path_or_io: SourceDocument.find(doc.id))
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          res2 = described_class.call(entity: user, pdf_path_or_io: SourceDocument.find(doc.id))
        end
      end

      [ t1, t2 ].each(&:join)

      expect(res1).to be_success
      expect(res2).to be_success

      # Exactly 2 candidates total, not 4
      expect(doc.reload.imported_transactions.count).to eq(2)
      expect(doc.status).to eq("success")
    end

    it "rolls back partial candidates when an unexpected error occurs during persistence" do
      pdf_text = <<~TEXT
        CHASE TOTAL CHECKING
        July 01, 2026 through July 31, 2026
        TRANSACTION DETAIL
        DATE     DESCRIPTION                                                                       AMOUNT          BALANCE
        07/02     Zelle Payment From Jane Doe Pncaa0Yqh12Q                            1,250.00        2,850.00
        07/15     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     200.00        1,500.00
      TEXT

      pdf_bytes = create_pdf_io(pdf_text).read

      doc = create(:source_document, entity: user, attachment_file: pdf_bytes, attachment_filename: "chase.pdf", status: "processing")

      call_count = 0
      allow_any_instance_of(ImportedTransaction).to receive(:save!).and_wrap_original do |m, *args|
        call_count += 1
        if call_count == 2
          raise StandardError, "Simulated crash after first candidate"
        end
        m.call(*args)
      end

      expect {
        described_class.call(entity: user, pdf_path_or_io: doc)
      }.to raise_error(StandardError, "Simulated crash after first candidate")

      # No partial candidates survive
      expect(doc.reload.imported_transactions.count).to eq(0)
      expect(doc.status).to eq("processing")
    end

    it "raises ActiveRecord::RecordInvalid and does not silently skip when external_reference is overlong (> 255 chars)" do
      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number 123456789
      TEXT

      io = create_pdf_io(pdf_text)

      allow_any_instance_of(ImportedTransactions::Parsers::Zelle).to receive(:parse).and_return(
        ImportedTransactions::IngestionResult.success(
          payer_name: "Jane Doe",
          payer_username: nil,
          amount_cents: 125_000,
          occurred_on: Date.new(2026, 3, 24),
          payment_method: "zelle",
          external_reference: "A" * 256,
          raw_text: pdf_text
        )
      )

      expect {
        described_class.call(entity: user, pdf_path_or_io: io)
      }.to raise_error(ActiveRecord::RecordInvalid) do |e|
        expect(e.record.errors[:external_reference]).to include("is too long (maximum is 255 characters)")
      end
    end

    it "creates only one SourceDocument and one candidate set when same Chase PDF is ingested twice sequentially" do
      pdf_text = <<~TEXT
        CHASE TOTAL CHECKING
        July 01, 2026 through July 31, 2026
        TRANSACTION DETAIL
        DATE     DESCRIPTION                                                                       AMOUNT          BALANCE
        07/02     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     300.00        1,300.00
        07/15     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     200.00        1,500.00
      TEXT

      pdf_bytes = create_pdf_io(pdf_text).read

      io1 = StringIO.new(pdf_bytes)
      res1 = described_class.call(entity: user, pdf_path_or_io: io1)
      expect(res1).to be_success
      expect(res1.value!.data[:imported_transactions].size).to eq(2)
      doc1 = res1.value!.data[:source_document]

      io2 = StringIO.new(pdf_bytes)
      res2 = described_class.call(entity: user, pdf_path_or_io: io2)
      expect(res2).to be_success
      expect(res2.value!.data[:imported_transactions].size).to eq(2)
      doc2 = res2.value!.data[:source_document]

      expect(doc2.id).to eq(doc1.id)
      expect(SourceDocument.where(entity: user).count).to eq(1)
      expect(ImportedTransaction.where(entity: user).count).to eq(2)
    end

    it "creates only one SourceDocument and one candidate set when same Chase PDF is ingested concurrently", truncation: true do
      pdf_text = <<~TEXT
        CHASE TOTAL CHECKING
        July 01, 2026 through July 31, 2026
        TRANSACTION DETAIL
        DATE     DESCRIPTION                                                                       AMOUNT          BALANCE
        07/02     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     300.00        1,300.00
        07/15     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     200.00        1,500.00
      TEXT

      pdf_bytes = create_pdf_io(pdf_text).read

      res1 = nil
      res2 = nil

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          res1 = described_class.call(entity: user, pdf_path_or_io: StringIO.new(pdf_bytes))
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          res2 = described_class.call(entity: user, pdf_path_or_io: StringIO.new(pdf_bytes))
        end
      end

      [ t1, t2 ].each(&:join)

      expect(res1).to be_success
      expect(res2).to be_success
      expect(SourceDocument.where(entity: user).count).to eq(1)
      expect(ImportedTransaction.where(entity: user).count).to eq(2)
    end

    it "does not deduplicate transactions merely by amount/date/payer when PDF bytes are different" do
      pdf_text1 = <<~TEXT
        CHASE TOTAL CHECKING
        July 01, 2026 through July 31, 2026
        TRANSACTION DETAIL
        DATE     DESCRIPTION                                                                       AMOUNT          BALANCE
        07/02     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     300.00        1,300.00
      TEXT

      pdf_text2 = <<~TEXT
        CHASE TOTAL CHECKING
        August 01, 2026 through August 31, 2026
        TRANSACTION DETAIL
        DATE     DESCRIPTION                                                                       AMOUNT          BALANCE
        07/02     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     300.00        1,300.00
      TEXT

      io1 = create_pdf_io(pdf_text1)
      io2 = create_pdf_io(pdf_text2)

      res1 = described_class.call(entity: user, pdf_path_or_io: io1)
      res2 = described_class.call(entity: user, pdf_path_or_io: io2)

      expect(res1).to be_success
      expect(res2).to be_success

      # Two distinct documents and two distinct candidates
      expect(SourceDocument.where(entity: user).count).to eq(2)
      expect(ImportedTransaction.where(entity: user).count).to eq(2)
    end

    it "ingests a PDF from a Tempfile with path and original_filename" do
      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number 123456789
      TEXT

      pdf_io = create_pdf_io(pdf_text)
      tempfile = Tempfile.new([ "test_receipt", ".pdf" ])
      tempfile.binmode
      tempfile.write(pdf_io.read)
      tempfile.flush
      tempfile.rewind

      def tempfile.original_filename
        "custom_name.pdf"
      end

      res = described_class.call(entity: user, pdf_path_or_io: tempfile)
      expect(res).to be_success
      expect(res.value!.data[:source_document].attachment_filename).to eq("custom_name.pdf")
      tempfile.close
      tempfile.unlink
    end

    it "ingests a PDF from a file path string" do
      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number 123456789
      TEXT

      pdf_io = create_pdf_io(pdf_text)
      tempfile = Tempfile.new([ "path_test", ".pdf" ])
      tempfile.binmode
      tempfile.write(pdf_io.read)
      tempfile.flush
      tempfile.close

      res = described_class.call(entity: user, pdf_path_or_io: tempfile.path)
      expect(res).to be_success
      expect(res.value!.data[:imported_transactions].size).to eq(1)
      tempfile.unlink
    end

    it "skips intra-document duplicates if parser yields the same external reference twice" do
      pdf_text = <<~TEXT
        Completed                         Jane Doe
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number DUP123
      TEXT

      io = create_pdf_io(pdf_text)

      r1 = ImportedTransactions::IngestionResult.success(
        payer_name: "Jane Doe",
        payer_username: nil,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle",
        external_reference: "DUP123",
        raw_text: pdf_text
      )
      r2 = ImportedTransactions::IngestionResult.success(
        payer_name: "Jane Doe",
        payer_username: nil,
        amount_cents: 125_000,
        occurred_on: Date.new(2026, 3, 24),
        payment_method: "zelle",
        external_reference: "DUP123",
        raw_text: pdf_text
      )

      allow_any_instance_of(ImportedTransactions::Parsers::Zelle).to receive(:parse).and_return([ r1, r2 ])

      res = described_class.call(entity: user, pdf_path_or_io: io)
      expect(res).to be_success
      expect(res.value!.data[:imported_transactions].size).to eq(1)
    end

    it "sets status to ambiguous when matched party belongs to multiple active tenancies" do
      prop1 = create(:property, entity: user)
      unit1 = create(:rentable_unit, property: prop1)
      t1 = create(:tenancy, rentable_unit: unit1, commencement_date: Date.new(2026, 1, 1), termination_date: Date.new(2026, 12, 31))

      prop2 = create(:property, entity: user)
      unit2 = create(:rentable_unit, property: prop2)
      t2 = create(:tenancy, rentable_unit: unit2, commencement_date: Date.new(2026, 1, 1), termination_date: Date.new(2026, 12, 31))

      payer = create(:party, entity: user, display_name: "Multi Tenant")
      create(:tenancy_party, tenancy: t1, party: payer, effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))
      create(:tenancy_party, tenancy: t2, party: payer, effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))

      pdf_text = <<~TEXT
        Completed                         Multi Tenant
        In moments
        Amount: $1,250.00
        Date: Mar 24, 2026
        Transaction number MULTI999
      TEXT

      io = create_pdf_io(pdf_text)
      res = described_class.call(entity: user, pdf_path_or_io: io)
      expect(res).to be_success
      txn = res.value!.data[:imported_transactions].first
      expect(txn.status).to eq("ambiguous")
      expect(txn.matched_party).to eq(payer)
      expect(txn.matched_tenancy).to be_nil
    end

    it "persists multiple Chase P2P credits sharing a Web ID, deduplicates identical statements by SHA-256, and flags overlapping statements via possible_duplicates" do
      statement_one_text = <<~TEXT
        CHASE TOTAL CHECKING
        July 01, 2026 through July 31, 2026
        TRANSACTION DETAIL
        07/02     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     300.00        1,300.00
        07/15     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     200.00        1,500.00
      TEXT
      io1 = create_pdf_io(statement_one_text)

      first_res = described_class.call(entity: user, pdf_path_or_io: io1)
      expect(first_res).to be_success
      first_txns = first_res.value!.data[:imported_transactions]
      expect(first_txns.size).to eq(2)
      expect(first_txns.map(&:amount_cents)).to contain_exactly(30_000, 20_000)

      # Re-uploading identical statement returns the same SourceDocument without creating new transactions
      io1.rewind
      expect {
        repeat_res = described_class.call(entity: user, pdf_path_or_io: io1)
        expect(repeat_res).to be_success
        expect(repeat_res.value!.data[:source_document].id).to eq(first_res.value!.data[:source_document].id)
      }.not_to change(ImportedTransaction, :count)

      # Overlapping statement with a matching P2P transaction surfaces possible_duplicates
      statement_two_text = <<~TEXT
        CHASE TOTAL CHECKING
        July 10, 2026 through August 10, 2026
        TRANSACTION DETAIL
        07/15     Oak Vly Com Bnk  P2P        Jane Doe     Web ID: 9000000021                     200.00        1,500.00
      TEXT
      io2 = create_pdf_io(statement_two_text)

      overlap_res = described_class.call(entity: user, pdf_path_or_io: io2)
      expect(overlap_res).to be_success
      overlap_txn = overlap_res.value!.data[:imported_transactions].first
      expect(overlap_txn.possible_duplicates).to contain_exactly(first_txns.find { |t| t.amount_cents == 20_000 })
    end

    it "ingests CSV and OFX statements, auto-matches outflows via VendorRule, and skips overlapping duplicates" do
      bank = create(:account, :operating_cash, entity: user, name: "Operating Checking")
      unit = create(:rentable_unit, property: property)
      tenancy = create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1))
      csv_tenant = create(:party, entity: user, display_name: "Arthur Dent")
      create(:tenancy_party, tenancy: tenancy, party: csv_tenant, role: "tenant")
      create(:vendor_rule, entity: user, match_pattern: "home depot", vendor_name: "Home Depot", property: property, rentable_unit: unit, expense_kind: "repairs")

      csv_bytes = <<~CSV
        Date,Description,Memo,Amount,Reference
        2026-04-05,HOME DEPOT #1234,Parts,-245.67,
        2026-04-02,Arthur Dent,April Rent,2200.00,CSV-IN-1
      CSV
      csv_doc = create(
        :source_document,
        entity: user,
        payment_account: bank,
        attachment_file: csv_bytes,
        attachment_filename: "april_bank.csv",
        attachment_content_type: "text/csv",
        status: "processing"
      )

      res1 = described_class.call(entity: user, pdf_path_or_io: csv_doc)
      expect(res1).to be_success
      expect(csv_doc.reload.document_type).to eq("csv_statement")
      txns = res1.value!.data[:imported_transactions]
      expect(txns.size).to eq(2)

      outflow = txns.find(&:outflow?)
      expect(outflow.transaction_kind).to eq("expense")
      expect(outflow.status).to eq("matched")
      expect(outflow.matched_property).to eq(property)
      expect(outflow.matched_rentable_unit).to eq(unit)
      expect(outflow.suggested_expense_kind).to eq("repairs")
      expect(outflow.payment_account).to eq(bank)

      inflow = txns.find(&:inflow?)
      expect(inflow.matched_party).to eq(csv_tenant)
      expect(inflow.matched_tenancy).to eq(tenancy)

      # Overlapping CSV row without external_reference and matching FITID row are skipped cleanly
      overlap_csv = <<~CSV
        Date,Description,Memo,Amount,Reference
        2026-04-05,HOME DEPOT #1234,Parts,-245.67,
        2026-04-02,Arthur Dent,April Rent,2200.00,CSV-IN-1
        2026-04-06,COMCAST UTILITY,Internet,-95.00,
      CSV
      csv_doc2 = create(
        :source_document,
        entity: user,
        payment_account: bank,
        attachment_file: overlap_csv,
        attachment_filename: "april_overlap.csv",
        attachment_content_type: "text/csv",
        status: "processing"
      )

      res2 = described_class.call(entity: user, pdf_path_or_io: csv_doc2)
      expect(res2).to be_success
      expect(res2.value!.data[:imported_transactions].size).to eq(1)
      expect(res2.value!.data[:imported_transactions].first.vendor_name).to eq("COMCAST UTILITY")

      ofx_bytes = <<~OFX
        OFXHEADER:100
        <OFX>
        <STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260409<TRNAMT>-75.00<FITID>OFX-9<NAME>CITY WATER</STMTTRN>
        </OFX>
      OFX
      ofx_doc = create(
        :source_document,
        entity: user,
        attachment_file: ofx_bytes,
        attachment_filename: "april.ofx",
        attachment_content_type: "application/x-ofx",
        status: "processing"
      )

      res3 = described_class.call(entity: user, pdf_path_or_io: ofx_doc)
      expect(res3).to be_success
      expect(ofx_doc.reload.document_type).to eq("ofx_statement")
      expect(res3.value!.data[:imported_transactions].first.vendor_name).to eq("CITY WATER")

      # Direct CSV / OFX IO uploads, malformed CSV parse_error, and empty CSV no_transactions_found
      csv_io = StringIO.new("Date,Description,Amount\n2026-04-12,HARDWARE,-20.00\n")
      csv_io.define_singleton_method(:original_filename) { "direct.csv" }
      csv_direct = described_class.call(entity: user, pdf_path_or_io: csv_io)
      expect(csv_direct).to be_success
      expect(csv_direct.value!.data[:imported_transactions].first.source).to eq("csv_upload")

      ofx_io = StringIO.new("OFXHEADER:100\n<OFX><STMTTRN><TRNTYPE>DEP<DTPOSTED>20260412<TRNAMT>500.00<FITID>O1<NAME>Arthur Dent</STMTTRN></OFX>")
      ofx_io.define_singleton_method(:original_filename) { "direct.ofx" }
      ofx_direct = described_class.call(entity: user, pdf_path_or_io: ofx_io)
      expect(ofx_direct).to be_success
      expect(ofx_direct.value!.data[:imported_transactions].first.source).to eq("ofx_upload")

      bad_csv = create(:source_document, entity: user, attachment_file: "Date,Desc,Amount\n\"bad", attachment_filename: "bad.csv", attachment_content_type: "text/csv")
      expect(described_class.call(entity: user, pdf_path_or_io: bad_csv).failure.code).to eq(:parse_error)

      empty_csv = create(:source_document, entity: user, attachment_file: "Date,Amount\n", attachment_filename: "empty.csv", attachment_content_type: "text/csv")
      expect(described_class.call(entity: user, pdf_path_or_io: empty_csv).failure.code).to eq(:no_transactions_found)

      ofx_io2 = StringIO.new("OFXHEADER:100\n<OFX><STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260413<TRNAMT>-35.00<FITID>O2<NAME>HARDWARE</STMTTRN></OFX>")
      ofx_io2.define_singleton_method(:original_filename) { "direct_out.qfx" }
      expect(described_class.call(entity: user, pdf_path_or_io: ofx_io2)).to be_success

      csv_mime_io = StringIO.new("Date,Description,Amount\n2026-04-15,MIME CSV,-15.00\n")
      csv_mime_io.define_singleton_method(:content_type) { "text/csv" }
      expect(described_class.call(entity: user, pdf_path_or_io: csv_mime_io)).to be_success

      ofx_mime_io = StringIO.new("DATA\n<OFX><STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260416<TRNAMT>-18.00<FITID>O3<NAME>MIME</STMTTRN></OFX>")
      ofx_mime_io.define_singleton_method(:content_type) { "application/x-ofx" }
      expect(described_class.call(entity: user, pdf_path_or_io: ofx_mime_io)).to be_success

      # Deduplicates same external_reference when appearing twice in the same CSV file
      dup_csv = create(:source_document, entity: user, attachment_file: "Date,Description,Amount,Reference\n2026-04-14,Vendor A,-10.00,DUP-1\n2026-04-14,Vendor A,-10.00,DUP-1\n", attachment_filename: "dup.csv", attachment_content_type: "text/csv")
      dup_res = described_class.call(entity: user, pdf_path_or_io: dup_csv)
      expect(dup_res).to be_success
      expect(dup_res.value!.data[:imported_transactions].size).to eq(1)

      # Cross-entity SourceDocument lookup returns :not_found
      other_entity = create(:entity)
      other_doc = create(:source_document, entity: other_entity)
      expect(described_class.call(entity: user, pdf_path_or_io: other_doc).failure.code).to eq(:not_found)
    end

    it "keeps repeated statement rows without a reference and skips only rows an earlier statement for the same account already holds" do
      bank = create(:account, :operating_cash, entity: user, name: "Operating Checking")
      other_bank = create(:account, :operating_cash, entity: user, name: "Second Checking")
      row = "2026-04-20,CORNER STORE,Supplies,-12.50,\n"
      header = "Date,Description,Memo,Amount,Reference\n"

      first_doc = create(:source_document, entity: user, payment_account: bank, attachment_file: header + row + row, attachment_filename: "first.csv", attachment_content_type: "text/csv")
      first = described_class.call(entity: user, pdf_path_or_io: first_doc)
      expect(first).to be_success
      expect(first.value!.data[:imported_transactions].size).to eq(2)

      overlap_doc = create(:source_document, entity: user, payment_account: bank, attachment_file: header + row + row + row, attachment_filename: "overlap.csv", attachment_content_type: "text/csv")
      overlap = described_class.call(entity: user, pdf_path_or_io: overlap_doc)
      expect(overlap).to be_success
      expect(overlap.value!.data[:imported_transactions].size).to eq(1)

      other_doc = create(:source_document, entity: user, payment_account: other_bank, attachment_file: header + row, attachment_filename: "other_account.csv", attachment_content_type: "text/csv")
      other = described_class.call(entity: user, pdf_path_or_io: other_doc)
      expect(other).to be_success
      expect(other.value!.data[:imported_transactions].size).to eq(1)
      expect(other.value!.data[:imported_transactions].first.payment_account).to eq(other_bank)
    end

    it "imports the same statement reference from two different accounts but skips it again for the same account" do
      bank = create(:account, :operating_cash, entity: user, name: "Operating Checking")
      other_bank = create(:account, :operating_cash, entity: user, name: "Second Checking")
      ofx = ->(amount) { "OFXHEADER:100\n<OFX><STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260421<TRNAMT>#{amount}<FITID>SHARED-1<NAME>CITY WATER</STMTTRN></OFX>" }

      first_doc = create(:source_document, entity: user, payment_account: bank, attachment_file: ofx.call("-40.00"), attachment_filename: "bank.ofx", attachment_content_type: "application/x-ofx")
      expect(described_class.call(entity: user, pdf_path_or_io: first_doc).value!.data[:imported_transactions].size).to eq(1)

      other_doc = create(:source_document, entity: user, payment_account: other_bank, attachment_file: ofx.call("-55.00"), attachment_filename: "other.ofx", attachment_content_type: "application/x-ofx")
      other = described_class.call(entity: user, pdf_path_or_io: other_doc)
      expect(other).to be_success
      expect(other.value!.data[:imported_transactions].size).to eq(1)
      expect(other.value!.data[:imported_transactions].first.payment_account).to eq(other_bank)

      repeat_doc = create(:source_document, entity: user, payment_account: bank, attachment_file: ofx.call("-40.00") + "\n", attachment_filename: "bank_again.ofx", attachment_content_type: "application/x-ofx")
      repeat = described_class.call(entity: user, pdf_path_or_io: repeat_doc)
      expect(repeat).to be_failure
      expect(repeat.failure.code).to eq(:no_transactions_found)
    end

    it "imports two deposited checks that share a check number" do
      bank = create(:account, :operating_cash, entity: user, name: "Operating Checking")
      csv = <<~CSV
        Details,Posting Date,Description,Amount,Type,Balance,Check or Slip #
        CREDIT,04/03/2026,Deposit Arthur Dent,1200.00,CHECK_DEPOSIT,3750.00,1001
        CREDIT,04/09/2026,Deposit Ford Prefect,1300.00,CHECK_DEPOSIT,5050.00,1001
      CSV
      doc = create(:source_document, entity: user, payment_account: bank, attachment_file: csv, attachment_filename: "checks.csv", attachment_content_type: "text/csv")

      result = described_class.call(entity: user, pdf_path_or_io: doc)
      expect(result).to be_success
      expect(result.value!.data[:imported_transactions].map(&:amount_cents)).to contain_exactly(120_000, 130_000)
    end


    it "leaves the tenancy blank when the payer has no tenancy on the payment date" do
      tenancy.update!(termination_date: Date.new(2025, 12, 31), agreement_type: "fixed_term")
      io = StringIO.new("Date,Description,Amount\n2026-04-02,Zelle Payment From Jane Doe Pnc999,2200.00\n")
      io.define_singleton_method(:original_filename) { "statement.csv" }

      transaction = described_class.call(entity: user, pdf_path_or_io: io).value!.data[:imported_transactions].sole

      expect(transaction).to have_attributes(matched_party: party, matched_tenancy: nil)
    end

    it "keeps the source it is given" do
      io = StringIO.new("Date,Description,Amount\n2026-04-02,Cafe,-5.00\n")
      io.define_singleton_method(:original_filename) { "statement.csv" }

      result = described_class.call(entity: user, pdf_path_or_io: io, source: "email")

      expect(result.value!.data[:imported_transactions].map(&:source)).to eq([ "email" ])
    end

    it "names a document after the file it was read from" do
      Tempfile.create([ "april", ".csv" ]) do |file|
        file.write("Date,Description,Amount\n2026-04-02,Cafe,-5.00\n")
        file.flush

        document = described_class.call(entity: user, pdf_path_or_io: file).value!.data[:source_document]
        expect(document).to have_attributes(attachment_filename: File.basename(file.path), attachment_content_type: "text/csv")
      end
    end

    it "refuses an empty file and a document whose attachment is gone" do
      expect { described_class.call(entity: user, pdf_path_or_io: StringIO.new("")) }.to raise_error(ArgumentError, "Empty PDF provided")

      document = create(:source_document, entity: user, status: "processing")
      document.file.purge
      expect { described_class.call(entity: user, pdf_path_or_io: document) }
        .to raise_error(StandardError, "Source document is missing attachment data")
      expect(document.reload.status).to eq("processing")
    end
  end
end
