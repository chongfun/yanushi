require "rails_helper"

RSpec.describe ImportedTransactions::Parsers::Registry do
  describe ".parser_for" do
    it "returns parser instances for known document types and nil for unknown" do
      expect(described_class.parser_for("csv_statement")).to be_a(ImportedTransactions::Parsers::Csv)
      expect(described_class.parser_for("ofx_statement")).to be_a(ImportedTransactions::Parsers::Ofx)
      expect(described_class.parser_for("chase_statement")).to be_a(ImportedTransactions::Parsers::ChaseStatement)
      expect(described_class.parser_for("zelle")).to be_a(ImportedTransactions::Parsers::Zelle)
      expect(described_class.parser_for("venmo")).to be_a(ImportedTransactions::Parsers::Venmo)
      expect(described_class.parser_for("unknown")).to be_nil
    end
  end

  describe ".detect_pdf_type and .detect_source_format" do
    it "detects PDF subformats and source file formats" do
      expect(described_class.detect_pdf_type("CHASE TRANSACTION DETAIL")).to eq("chase_statement")
      expect(described_class.detect_pdf_type("Venmo Payment Transaction ID 12345")).to eq("venmo")
      expect(described_class.detect_pdf_type("Zelle sent you money")).to eq("zelle")
      expect(described_class.detect_pdf_type("Random statement")).to eq("unknown")

      pdf_doc = build(:source_document, attachment_content_type: "application/pdf")
      csv_doc = build(:source_document, attachment_content_type: "text/csv")
      ofx_doc = build(:source_document, attachment_content_type: "application/x-ofx")
      unknown_doc = build(:source_document, attachment_content_type: "application/octet-stream")

      expect(described_class.detect_source_format(source_document: pdf_doc, filename: "a.pdf", bytes: "%PDF-1.4")).to eq(:pdf)
      expect(described_class.detect_source_format(source_document: ofx_doc, filename: "a.qfx", bytes: "<OFX>")).to eq(:ofx)
      expect(described_class.detect_source_format(source_document: csv_doc, filename: "a.csv", bytes: "Date,Amount\n")).to eq(:csv)
      expect(described_class.detect_source_format(source_document: unknown_doc, filename: "a.bin", bytes: "abc")).to eq(:pdf)
    end
  end
end
