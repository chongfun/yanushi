require "rails_helper"

RSpec.describe DocumentAttachments::UploadService do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:expense) { create(:expense, entity: entity, property: property) }

  def uploaded_io(bytes, filename:, content_type: "application/octet-stream")
    io = StringIO.new(bytes)
    io.define_singleton_method(:original_filename) { filename }
    io.define_singleton_method(:content_type) { content_type }
    io
  end

  describe ".call" do
    it "uploads a valid PDF and computes canonical metadata and SHA-256" do
      pdf_bytes = "%PDF-1.4 sample receipt"
      file = uploaded_io(pdf_bytes, filename: "../invoices/home_depot.pdf", content_type: "application/pdf")

      result = described_class.call(
        entity: entity,
        attachable: expense,
        file: file,
        category: "invoice",
        description: "  Home Depot  "
      )

      expect(result).to be_success
      attachment = result.value!.data[:document_attachment]
      expect(attachment.filename).to eq("home_depot.pdf")
      expect(attachment.content_type).to eq("application/pdf")
      expect(attachment.byte_size).to eq(pdf_bytes.bytesize)
      expect(attachment.sha256).to eq(Digest::SHA256.hexdigest(pdf_bytes))
      expect(attachment.description).to eq("Home Depot")
      expect(attachment.file.attached?).to be(true)
      expect(attachment.file.download).to eq(pdf_bytes)
    end

    it "detects JPEG, PNG, and WebP magic bytes and parses property tax_year" do
      jpeg = uploaded_io("\xFF\xD8\xFF\xE0jpegdata".b, filename: "photo.jpg")
      png = uploaded_io("\x89PNG\r\n\x1A\npngdata".b, filename: "scan.png")
      webp = uploaded_io("RIFF1234WEBPvp8".b, filename: "img.webp")

      r1 = described_class.call(entity: entity, attachable: property, file: jpeg, category: "tax_bill", tax_year: "2025")
      r2 = described_class.call(entity: entity, attachable: property, file: png, category: "insurance_policy", tax_year: 2025)
      r3 = described_class.call(entity: entity, attachable: expense, file: webp)

      expect(r1).to be_success
      expect(r1.value!.data[:document_attachment].content_type).to eq("image/jpeg")
      expect(r1.value!.data[:document_attachment].tax_year).to eq(2025)
      expect(r2).to be_success
      expect(r2.value!.data[:document_attachment].content_type).to eq("image/png")
      expect(r3).to be_success
      expect(r3.value!.data[:document_attachment].content_type).to eq("image/webp")
      expect(r3.value!.data[:document_attachment].category).to eq("receipt")
    end

    it "rejects spoofed HTML disguised as PDF" do
      spoofed = uploaded_io("<html><script>alert(1)</script></html>", filename: "fake.pdf", content_type: "application/pdf")

      result = described_class.call(entity: entity, attachable: expense, file: spoofed, category: "receipt")

      expect(result).to be_failure
      expect(result.failure.code).to eq(:unsupported_content_type)
    end

    it "rejects missing, empty, or oversized files" do
      expect(described_class.call(entity: entity, attachable: expense, file: nil).failure.code).to eq(:missing_file)

      empty = uploaded_io("", filename: "empty.pdf")
      expect(described_class.call(entity: entity, attachable: expense, file: empty).failure.code).to eq(:invalid_file)

      huge = uploaded_io("%PDF-1.4" + ("a" * (DocumentAttachment::MAX_FILE_SIZE + 1)), filename: "huge.pdf")
      expect(described_class.call(entity: entity, attachable: expense, file: huge).failure.code).to eq(:file_too_large)

      sized_io = uploaded_io("%PDF-1.4 small", filename: "small.pdf")
      sized_io.define_singleton_method(:size) { DocumentAttachment::MAX_FILE_SIZE + 1 }
      expect(described_class.call(entity: entity, attachable: expense, file: sized_io).failure.code).to eq(:file_too_large)

      spoofed_size_io = uploaded_io("%PDF-1.4" + ("x" * (DocumentAttachment::MAX_FILE_SIZE + 1)), filename: "spoofed_size.pdf")
      spoofed_size_io.define_singleton_method(:size) { 100 }
      expect(described_class.call(entity: entity, attachable: expense, file: spoofed_size_io).failure.code).to eq(:file_too_large)

      plain_reader = Object.new
      plain_reader.define_singleton_method(:read) { "%PDF-1.4 stream" }
      plain_reader.define_singleton_method(:path) { "/tmp/stream.pdf" }
      res = described_class.call(entity: entity, attachable: expense, file: plain_reader, category: "receipt")
      expect(res).to be_success
      expect(res.value!.data[:document_attachment].filename).to eq("stream.pdf")
    end

    it "supports Tempfile paths without original_filename and ignores blank or non-numeric tax_year" do
      Tempfile.create([ "lease", ".pdf" ]) do |tf|
        tf.binmode
        tf.write("%PDF-1.4 from file")
        tf.rewind

        r1 = described_class.call(entity: entity, attachable: property, file: tf, category: "tax_bill", tax_year: "  ")
        expect(r1).to be_success
        expect(r1.value!.data[:document_attachment].tax_year).to be_nil

        r2 = described_class.call(entity: entity, attachable: property, file: tf, category: "tax_bill", tax_year: "not-a-year")
        expect(r2).to be_success
        expect(r2.value!.data[:document_attachment].tax_year).to be_nil
      end
    end

    it "rejects cross-entity attachables and invalid categories" do
      other_entity = create(:entity)
      other_expense = create(:expense, entity: other_entity, property: create(:property, entity: other_entity))

      cross = described_class.call(entity: entity, attachable: other_expense, file: uploaded_io("%PDF-1.4", filename: "a.pdf"))
      expect(cross).to be_failure
      expect(cross.failure.code).to eq(:invalid_attachable)

      bad_cat = described_class.call(entity: entity, attachable: expense, file: uploaded_io("%PDF-1.4", filename: "a.pdf"), category: "form_1098")
      expect(bad_cat).to be_failure
      expect(bad_cat.failure.code).to eq(:validation_error)
    end
  end
end
