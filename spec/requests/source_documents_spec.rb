require "rails_helper"

RSpec.describe "SourceDocuments", type: :request do
  let(:user) { create(:user) }

  before do
    sign_in_as(user)
  end

  describe "GET /source_documents/new" do
    it "renders upload form" do
      get new_source_document_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Upload statement")
    end
  end

  describe "POST /source_documents" do
    it "uploads document and redirects to the Inbox processing view" do
      pdf_file = fixture_file_upload(
        "receipts/202604 Zelle.pdf",
        "application/pdf"
      )

      post source_documents_path, params: {
        source_document: {
          pdf_file: pdf_file
        }
      }

      expect(response).to redirect_to(inbox_path(view: "processing"))
      expect(response).to have_http_status(:see_other)
      follow_redirect!
      expect(response.body).to include("Document uploaded. It is being processed")
    end

    it "shows informative notice when re-uploading an already processing document" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      create(:source_document, entity: user.default_entity, attachment_file: pdf_file.read, status: "processing")
      pdf_file.rewind

      post source_documents_path, params: { source_document: { pdf_file: pdf_file } }

      expect(response).to redirect_to(inbox_path(view: "processing"))
      follow_redirect!
      expect(response.body).to include("This document is already being processed in the background.")
    end

    it "shows informative notice when re-uploading an already processed document" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      create(:source_document, entity: user.default_entity, attachment_file: pdf_file.read, status: "success")
      pdf_file.rewind

      post source_documents_path, params: { source_document: { pdf_file: pdf_file } }

      expect(response).to redirect_to(inbox_path)
      follow_redirect!
      expect(response.body).to include("This document has already been processed successfully.")
    end

    it "shows informative alert when re-uploading a failed document, prompting Retry" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf")
      create(:source_document, entity: user.default_entity, attachment_file: pdf_file.read, status: "failed", error_message: "Format error")
      pdf_file.rewind

      post source_documents_path, params: { source_document: { pdf_file: pdf_file } }

      expect(response).to redirect_to(inbox_path(view: "processing"))
      follow_redirect!
      expect(response.body).to include("This document previously failed processing. Use Retry on the Processing tab to run it again.")
    end

    it "normalizes spoofed upload content_type to application/pdf" do
      pdf_file = fixture_file_upload("receipts/202604 Zelle.pdf", "text/html")

      post source_documents_path, params: { source_document: { pdf_file: pdf_file } }

      expect(response).to redirect_to(inbox_path(view: "processing"))
      expect(user.default_entity.source_documents.last.attachment_content_type).to eq("application/pdf")
    end

    it "shows the form again with the error on the file field when the upload fails" do
      post source_documents_path, params: {
        source_document: {
          pdf_file: nil
        }
      }

      expect(response).to have_http_status(:unprocessable_content)
      expect(flash[:alert]).to be_nil

      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("[role='alert']").text).to include("Statement couldn't be uploaded. 1 field needs a fix.")
      expect(doc.css("[role='alert'] li").map(&:text)).to eq([ "Please select a PDF, CSV, or OFX/QFX file to upload." ])
      field = doc.at_css("#source_document_pdf_file")
      expect(field["aria-invalid"]).to eq("true")
      expect(field["aria-describedby"].split).to include("source_document_pdf_hint", "source_document_pdf_file-error")
    end

    it "puts the error on the account field when the account can't be found" do
      post source_documents_path, params: {
        source_document: { pdf_file: fixture_file_upload("receipts/202604 Zelle.pdf", "application/pdf"), payment_account_id: 999_999 }
      }

      expect(response).to have_http_status(:unprocessable_content)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("#source_document_payment_account_id")["aria-invalid"]).to eq("true")
      expect(doc.at_css("#source_document_payment_account_id-error").text).to eq("Selected financial account was not found.")
      expect(doc.at_css("#source_document_pdf_file")["aria-invalid"]).to be_nil
    end

    it "uploads CSV and OFX files linked to a financial account" do
      bank = create(:account, :operating_cash, entity: user.default_entity, name: "Operating Checking")
      csv_file = Tempfile.new([ "chase", ".csv" ])
      csv_file.write("Date,Description,Amount\n2026-04-05,HOME DEPOT,-125.00\n")
      csv_file.rewind
      csv_upload = Rack::Test::UploadedFile.new(csv_file.path, "text/csv", original_filename: "chase.csv")

      expect {
        post source_documents_path, params: {
          source_document: { pdf_file: csv_upload, payment_account_id: bank.id }
        }
      }.to change(SourceDocument, :count).by(1)

      doc = SourceDocument.order(:id).last
      expect(doc.attachment_content_type).to eq("text/csv")
      expect(doc.payment_account).to eq(bank)
      expect(response).to redirect_to(inbox_path(view: "processing"))

      ofx_file = Tempfile.new([ "bank", ".ofx" ])
      ofx_file.write("OFXHEADER:100\n<OFX><STMTTRN><TRNAMT>-50.00</STMTTRN></OFX>\n")
      ofx_file.rewind
      ofx_upload = Rack::Test::UploadedFile.new(ofx_file.path, "application/x-ofx", original_filename: "bank.ofx")

      post source_documents_path, params: {
        source_document: { pdf_file: ofx_upload }
      }
      expect(SourceDocument.order(:id).last.attachment_content_type).to eq("application/x-ofx")

      get download_source_document_path(doc)
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to eq("text/csv")

      get new_source_document_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Operating Checking")
    end
  end

  describe "GET /source_documents/:id/download" do
    it "sends document as a safe attachment with application/pdf and nosniff" do
      doc = create(:source_document, entity: user.default_entity, attachment_file: "test bytes", attachment_filename: "doc.pdf", attachment_content_type: "text/html")

      get download_source_document_path(doc)
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq("test bytes")
      expect(response.content_type).to eq("application/pdf")
      expect(response.headers["Content-Disposition"]).to start_with("attachment")
      expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
      expect(response.headers["Content-Security-Policy"]).to eq("default-src 'none'; sandbox")
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
    end

    it "redirects with alert if attachment is missing" do
      doc = create(:source_document, entity: user.default_entity)
      doc.file.attachment.destroy!

      get download_source_document_path(doc)
      expect(response).to redirect_to(inbox_path(view: "processing"))
      follow_redirect!
      expect(response.body).to include("Document attachment data is missing.")

      doc2 = create(:source_document, entity: user.default_entity)
      FileUtils.rm_f(ActiveStorage::Blob.service.path_for(doc2.file.blob.key))
      get download_source_document_path(doc2)
      expect(response).to redirect_to(inbox_path(view: "processing"))
      follow_redirect!
      expect(response.body).to include("Document attachment data is missing.")
    end
  end

  describe "DELETE /source_documents/:id" do
    it "deletes document and redirects" do
      doc = create(:source_document, entity: user.default_entity)

      delete source_document_path(doc)
      expect(response).to redirect_to(inbox_path(view: "processing"))
      follow_redirect!
      expect(response.body).to include("Upload record was removed.")
    end

    it "redirects with alert if deletion fails due to confirmed transactions" do
      doc = create(:source_document, entity: user.default_entity)
      create(:imported_transaction, :confirmed_receipt, entity: user.default_entity, source_document: doc)

      delete source_document_path(doc)
      expect(response).to redirect_to(inbox_path(view: "processing"))
      follow_redirect!
      expect(response.body).to include("Cannot delete document with confirmed transactions")
    end
  end

  describe "POST /source_documents/:id/retry" do
    it "retries a failed document and redirects with notice" do
      doc = create(:source_document, entity: user.default_entity, status: "failed", error_message: "Old error")

      expect {
        post retry_source_document_path(doc)
      }.to have_enqueued_job(IngestSourceDocumentJob).with(doc.id)

      expect(response).to redirect_to(inbox_path(view: "processing"))
      follow_redirect!
      expect(response.body).to include("Document processing has been re-queued in the background.")
      expect(doc.reload.status).to eq("processing")
    end

    it "redirects with alert if retry fails" do
      doc = create(:source_document, entity: user.default_entity, status: "success")

      post retry_source_document_path(doc)
      expect(response).to redirect_to(inbox_path(view: "processing"))
      follow_redirect!
      expect(response.body).to include("Document has already been processed successfully.")
    end
  end
end
