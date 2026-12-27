require "rails_helper"

RSpec.describe SourceDocuments::UploadService do
  let(:user) { create(:entity) }

  describe "#call" do
    it "uploads a valid PDF and queues an IngestSourceDocumentJob" do
      pdf_file = fixture_file_upload(
        "receipts/202604 Zelle.pdf",
        "application/pdf"
      )

      expect {
        result = described_class.call(entity: user, pdf_param: pdf_file)
        expect(result).to be_success
        doc = result.value!.data[:source_document]
        expect(result.value!.data[:upload_status]).to eq(:queued)
        expect(doc.entity).to eq(user)
        expect(doc.status).to eq("processing")
        expect(doc.document_type).to eq("unknown")
      }.to have_enqueued_job(IngestSourceDocumentJob)
       .and change(SourceDocument, :count).by(1)
    end

    it "rejects missing file" do
      result = described_class.call(entity: user, pdf_param: nil)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:missing_file)
    end

    it "names the account field for an account it can't find, and the file for anything else" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")

      unknown_account = described_class.call(entity: user, pdf_param: pdf_file, payment_account_id: 999_999)
      expect(unknown_account.failure).to have_attributes(code: :invalid_payment_account, field: :payment_account_id)

      no_file = described_class.call(entity: user, pdf_param: nil)
      expect(no_file.failure).to have_attributes(code: :missing_file, field: :pdf_file)
    end

    it "sanitizes directory traversal and control characters in uploaded filenames" do
      pdf_file = StringIO.new("%PDF-1.4\nsample")
      pdf_file.define_singleton_method(:original_filename) { "../../etc/passwd\r\n.pdf" }
      pdf_file.define_singleton_method(:content_type) { "application/pdf" }
      pdf_file.define_singleton_method(:size) { pdf_file.string.bytesize }

      result = described_class.call(entity: user, pdf_param: pdf_file)
      expect(result).to be_success
      doc = result.value!.data[:source_document]
      expect(doc.attachment_filename).to eq("passwd.pdf")
    end

    it "rejects non-PDF file header" do
      file = StringIO.new("not a real pdf header")
      def file.original_filename; "test.txt"; end
      def file.content_type; "text/plain"; end
      def file.size; 20; end

      result = described_class.call(entity: user, pdf_param: file)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:invalid_file_type)
    end

    it "rejects file exceeding 10MB limit" do
      file = StringIO.new("%PDF-1.4")
      def file.original_filename; "large.pdf"; end
      def file.content_type; "application/pdf"; end
      def file.size; 11.megabytes; end

      result = described_class.call(entity: user, pdf_param: file)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:file_too_large)
    end

    it "handles ActiveRecord::RecordInvalid" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      allow(user.source_documents).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(SourceDocument.new))

      result = described_class.call(entity: user, pdf_param: pdf_file)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:validation_error)
    end

    it "handles unexpected exceptions" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      allow(user.source_documents).to receive(:find_by).and_return(nil)
      allow(user.source_documents).to receive(:create!).and_raise(StandardError, "Unexpected disk failure")

      result = described_class.call(entity: user, pdf_param: pdf_file)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:unexpected_error)
    end

    it "returns existing SourceDocument without enqueuing a duplicate job when identical file is uploaded twice sequentially" do
      pdf_file1 = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      pdf_file2 = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")

      res1 = described_class.call(entity: user, pdf_param: pdf_file1)
      expect(res1).to be_success
      doc1 = res1.value!.data[:source_document]
      expect(res1.value!.data[:upload_status]).to eq(:queued)

      expect {
        res2 = described_class.call(entity: user, pdf_param: pdf_file2)
        expect(res2).to be_success
        doc2 = res2.value!.data[:source_document]
        expect(res2.value!.data[:upload_status]).to eq(:already_processing)
        expect(doc2.id).to eq(doc1.id)
      }.not_to have_enqueued_job(IngestSourceDocumentJob)

      expect(user.source_documents.count).to eq(1)
    end

    it "distinguishes status for existing processed vs failed vs processing documents" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      res1 = described_class.call(entity: user, pdf_param: pdf_file)
      doc = res1.value!.data[:source_document]

      # When existing document is success
      doc.update_columns(status: "success")
      pdf_file2 = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      res2 = described_class.call(entity: user, pdf_param: pdf_file2)
      expect(res2).to be_success
      expect(res2.value!.data[:upload_status]).to eq(:already_processed)

      # When existing document is failed
      doc.update_columns(status: "failed", error_message: "Parse error")
      pdf_file3 = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      res3 = described_class.call(entity: user, pdf_param: pdf_file3)
      expect(res3).to be_success
      expect(res3.value!.data[:upload_status]).to eq(:retry_required)
    end

    it "safely handles concurrent duplicate uploads returning the same SourceDocument", truncation: true do
      res1 = nil
      res2 = nil

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
          res1 = described_class.call(entity: user, pdf_param: pdf_file)
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
          res2 = described_class.call(entity: user, pdf_param: pdf_file)
        end
      end

      [ t1, t2 ].each(&:join)

      expect(res1).to be_success
      expect(res2).to be_success
      expect(res1.value!.data[:source_document].id).to eq(res2.value!.data[:source_document].id)
      expect(user.source_documents.count).to eq(1)
    end

    it "does not queue a new background job when an existing failed document is re-uploaded" do
      pdf_file1 = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      res1 = described_class.call(entity: user, pdf_param: pdf_file1)
      expect(res1).to be_success
      doc = res1.value!.data[:source_document]
      doc.update_columns(status: "failed", error_message: "Simulated parse failure")

      pdf_file2 = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      expect {
        res2 = described_class.call(entity: user, pdf_param: pdf_file2)
        expect(res2).to be_success
        expect(res2.value!.data[:source_document].id).to eq(doc.id)
        expect(res2.value!.data[:upload_status]).to eq(:retry_required)
      }.not_to have_enqueued_job(IngestSourceDocumentJob)

      expect(doc.reload.status).to eq("failed")
    end

    it "transitions SourceDocument to failed on enqueue error, ensuring concurrent duplicate upload sees a durable recoverable document" do
      pdf_file1 = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      pdf_file2 = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")

      allow(IngestSourceDocumentJob).to receive(:perform_later).and_raise(StandardError, "Queue connection error")

      expect {
        result = described_class.call(entity: user, pdf_param: pdf_file1)
        expect(result).to be_failure
        expect(result.failure.code).to eq(:unexpected_error)
      }.to change(SourceDocument, :count).by(1)

      doc = user.source_documents.first
      expect(doc.status).to eq("failed")
      expect(doc.error_message).to include("Queue connection error")

      # Concurrent or subsequent upload observes the durable document without disappearing
      allow(IngestSourceDocumentJob).to receive(:perform_later).and_call_original
      res2 = described_class.call(entity: user, pdf_param: pdf_file2)
      expect(res2).to be_success
      expect(res2.value!.data[:source_document].id).to eq(doc.id)
      expect(res2.value!.data[:upload_status]).to eq(:retry_required)
      expect(SourceDocument.exists?(res2.value!.data[:source_document].id)).to be(true)

      # User can retry the durable failed document
      retry_res = SourceDocuments::RetryService.call(entity: user, document: doc)
      expect(retry_res).to be_success
      expect(doc.reload.status).to eq("processing")
    end

    it "handles concurrent duplicate upload where initial upload encounters enqueue failure", truncation: true do
      res1 = nil
      res2 = nil
      q1 = Queue.new

      allow(IngestSourceDocumentJob).to receive(:perform_later) do |*args|
        if Thread.current[:fail_enqueue]
          q1.push(:created)
          raise StandardError, "Queue timeout"
        end
        nil
      end

      t1 = Thread.new do
        Thread.current[:fail_enqueue] = true
        ActiveRecord::Base.connection_pool.with_connection do
          pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
          res1 = described_class.call(entity: user, pdf_param: pdf_file)
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          q1.pop
          pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
          res2 = described_class.call(entity: user, pdf_param: pdf_file)
        end
      end

      [ t1, t2 ].each(&:join)

      expect(user.source_documents.count).to eq(1)
      doc = user.source_documents.first
      expect(doc.status).to eq("failed")

      expect(res1).to be_failure
      expect(res2).to be_success
      expect(res2.value!.data[:source_document].id).to eq(doc.id)
      expect(SourceDocument.exists?(res2.value!.data[:source_document].id)).to be(true)
    end

    it "returns validation error when document creation fails validation" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      allow(user.source_documents).to receive(:create!).and_raise(
        ActiveRecord::RecordInvalid.new(SourceDocument.new.tap { |d| d.errors.add(:base, "Invalid document structure") })
      )
      res = described_class.call(entity: user, pdf_param: pdf_file)
      expect(res).to be_failure
      expect(res.failure.code).to eq(:validation_error)
    end

    it "returns :already_processing for existing document with status 'processing' or other status" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      res1 = described_class.call(entity: user, pdf_param: pdf_file)
      expect(res1).to be_success
      doc = res1.value!.data[:source_document]
      doc.update_columns(status: "custom_status")

      pdf_file2 = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      res2 = described_class.call(entity: user, pdf_param: pdf_file2)
      expect(res2).to be_success
      expect(res2.value!.data[:upload_status]).to eq(:already_processing)
    end

    it "handles RecordNotUnique on a non-sha256 column by failing with unexpected_error" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      allow(user.source_documents).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique, "other constraint")
      allow(user.source_documents).to receive(:find_by).and_return(nil)

      result = described_class.call(entity: user, pdf_param: pdf_file)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:unexpected_error)
    end

    it "accepts CSV and OFX uploads with valid payment_account and rejects invalid payment_account or empty files" do
      checking = create(:account, :operating_cash, entity: user, name: "Checking")
      other_entity = create(:entity)
      foreign_acct = create(:account, :operating_cash, entity: other_entity, name: "Foreign")

      csv = StringIO.new("Date,Amount\n2026-04-01,-10.00\n")
      csv.define_singleton_method(:original_filename) { "stmt.csv" }
      res_bad_acct = described_class.call(entity: user, pdf_param: csv, payment_account_id: foreign_acct.id)
      expect(res_bad_acct).to be_failure
      expect(res_bad_acct.failure.code).to eq(:invalid_payment_account)

      empty_file = StringIO.new("")
      empty_file.define_singleton_method(:original_filename) { "empty.csv" }
      expect(described_class.call(entity: user, pdf_param: empty_file).failure.code).to eq(:invalid_file_type)

      res_csv = described_class.call(entity: user, pdf_param: csv, payment_account_id: checking.id)
      expect(res_csv).to be_success
      expect(res_csv.value!.data[:source_document].attachment_content_type).to eq("text/csv")
      expect(res_csv.value!.data[:source_document].payment_account).to eq(checking)

      ofx = StringIO.new("OFXHEADER:100\n<OFX><STMTTRN><TRNAMT>-10.00</STMTTRN></OFX>")
      ofx.define_singleton_method(:original_filename) { "stmt.qfx" }
      res_ofx = described_class.call(entity: user, pdf_param: ofx)
      expect(res_ofx).to be_success
      expect(res_ofx.value!.data[:source_document].attachment_content_type).to eq("application/x-ofx")
    end

    it "accepts a UTF-8 CSV whose multibyte character straddles the sampled prefix" do
      content = "Date,Description,Amount\n" + ("a" * (511 - "Date,Description,Amount\n".bytesize)) + "\u00e9,-10.00\n2026-04-01,Cafe,-5.00\n"
      expect(content.b.byteslice(511, 2)).to eq("\u00e9".b)
      csv = StringIO.new(content)
      csv.define_singleton_method(:original_filename) { "accented.csv" }

      result = described_class.call(entity: user, pdf_param: csv)
      expect(result).to be_success
      expect(result.value!.data[:source_document].attachment_content_type).to eq("text/csv")
    end

    it "still rejects a CSV whose sampled prefix is not UTF-8" do
      content = "Date,Description,Amount\n\xFF\xFE broken,-10.00\n".b
      csv = StringIO.new(content)
      csv.define_singleton_method(:original_filename) { "broken.csv" }

      result = described_class.call(entity: user, pdf_param: csv)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:invalid_file_type)
    end


    # The type is read from the first 512 bytes, so the last character there
    # can be cut anywhere.
    {
      "a 3-byte character with 1 byte sampled" => [ "€", 1 ],
      "a 3-byte character with 2 bytes sampled" => [ "€", 2 ],
      "a 4-byte character with 3 bytes sampled" => [ "🏠", 3 ]
    }.each do |name, (character, sampled)|
      it "accepts a CSV cut inside #{name}" do
        result = described_class.call(entity: user, pdf_param: csv_with_sample_ending_in(character.b.byteslice(0, sampled), rest: character.b.byteslice(sampled..)))

        expect(result).to be_success
        expect(result.value!.data[:source_document].attachment_content_type).to eq("text/csv")
      end
    end

    {
      "a byte that never starts a character" => "\xFF".b,
      "a continuation byte with no character before it" => "\x80".b,
      "a finished character followed by a stray byte" => "é\x80".b
    }.each do |name, tail|
      it "rejects a CSV whose sample ends in #{name}" do
        result = described_class.call(entity: user, pdf_param: csv_with_sample_ending_in(tail, rest: "".b))

        expect(result).to be_failure
        expect(result.failure.code).to eq(:invalid_file_type)
      end
    end

    def csv_with_sample_ending_in(tail, rest:)
      header = "Date,Description,Amount\n".b
      sample = header + ("a" * (described_class::SAMPLE_BYTES - header.bytesize - tail.bytesize)).b + tail
      csv = StringIO.new(sample + rest + ",-10.00\n2026-04-01,Cafe,-5.00\n".b)
      csv.define_singleton_method(:original_filename) { "statement.csv" }
      csv
    end
  end
end
