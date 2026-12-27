require "rails_helper"

RSpec.describe "DocumentAttachments", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:expense) { create(:expense, entity: entity, property: property, paid_on: Date.new(2025, 5, 10)) }

  let(:pdf_upload) do
    tempfile = Tempfile.new([ "receipt", ".pdf" ])
    tempfile.binmode
    tempfile.write("%PDF-1.4\n%Test receipt bytes")
    tempfile.rewind
    Rack::Test::UploadedFile.new(tempfile.path, "application/pdf", original_filename: "vendor_receipt.pdf")
  end

  before do
    sign_in_as(user)
  end

  describe "authentication and Active Storage route exposure" do
    it "requires sign in and does not expose unauthenticated Active Storage routes" do
      attachment = create(:document_attachment, entity: entity, attachable: expense, category: "receipt")

      sign_out
      get download_document_attachment_path(entity_id: entity.id, id: attachment.id)
      expect(response).to redirect_to(new_session_path)

      get "/rails/active_storage/blobs/redirect/#{attachment.file.blob.signed_id}/#{attachment.filename}"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST nested upload routes" do
    it "uploads a receipt onto an Expense and renders it on expense show" do
      expect {
        post expense_document_attachments_path(expense), params: {
          document_attachment: { file: pdf_upload, category: "receipt", description: "Plumber invoice" }
        }
      }.to change(DocumentAttachment, :count).by(1)

      expect(response).to redirect_to(expense_path(expense))
      follow_redirect!
      expect(response.body).to include("Document uploaded.")
      expect(response.body).to include("vendor_receipt.pdf")
      expect(response.body).to include("Plumber invoice")
    end

    it "uploads a lease addendum onto a Tenancy and redirects to agreement show" do
      expect {
        post tenancy_document_attachments_path(tenancy), params: {
          document_attachment: { file: pdf_upload, category: "lease_addendum" }
        }
      }.to change(DocumentAttachment, :count).by(1)

      expect(response).to redirect_to(tenancy_agreement_path(tenancy))
      follow_redirect!
      expect(response.body).to include("vendor_receipt.pdf")
      expect(response.body).to include("Lease addendum")
    end

    it "uploads a Form 1098 onto a Property (Tax tab & Overview tab)" do
      expect {
        post property_document_attachments_path(property), params: {
          document_attachment: { file: pdf_upload, category: "form_1098", tax_year: 2025 }
        }
      }.to change(DocumentAttachment, :count).by(1)

      expect(response).to redirect_to(property_tax_path(property, year: 2025))
      follow_redirect!
      expect(response.body).to include("vendor_receipt.pdf")
      expect(response.body).to include("Form 1098")

      post property_document_attachments_path(property), params: {
        document_attachment: { file: pdf_upload, category: "insurance_policy", return_to: "overview" }
      }
      expect(response).to redirect_to(property_path(property))
      follow_redirect!
      expect(response.body).to include("Insurance policy")
    end

    it "rejects spoofed files and renders alert feedback" do
      spoof = Tempfile.new([ "fake", ".pdf" ])
      spoof.write("<html>not a pdf</html>")
      spoof.rewind
      upload = Rack::Test::UploadedFile.new(spoof.path, "application/pdf", original_filename: "fake.pdf")

      expect {
        post expense_document_attachments_path(expense), params: {
          document_attachment: { file: upload, category: "receipt" }
        }
      }.not_to change(DocumentAttachment, :count)

      expect(response).to redirect_to(expense_path(expense))
      follow_redirect!
      expect(response.body).to include("Unsupported or invalid file format.")
    end
  end

  describe "GET /document_attachments/:id/download" do
    it "streams the attachment with safe security headers" do
      png_bytes = "\x89PNG\r\n\x1A\npayload".b
      attachment = create(
        :document_attachment,
        entity: entity,
        attachable: property,
        category: "tax_bill",
        tax_year: 2025,
        filename: "county_tax.png",
        content_type: "image/png",
        byte_size: png_bytes.bytesize,
        sha256: Digest::SHA256.hexdigest(png_bytes),
        file_bytes: png_bytes
      )

      get download_document_attachment_path(attachment)

      expect(response).to have_http_status(:ok)
      expect(response.body.b).to eq(png_bytes)
      expect(response.content_type).to eq("image/png")
      expect(response.headers["Content-Disposition"]).to start_with("attachment")
      expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
      expect(response.headers["Content-Security-Policy"]).to eq("default-src 'none'; sandbox")
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
    end

    it "redirects with an alert if blob is missing or file is missing on disk" do
      attachment = create(:document_attachment, entity: entity, attachable: expense, category: "receipt")
      FileUtils.rm_f(ActiveStorage::Blob.service.path_for(attachment.file.blob.key))

      get download_document_attachment_path(attachment)
      expect(response).to redirect_to(expense_path(expense))
      follow_redirect!
      expect(response.body).to include("Document attachment data is missing.")

      attachment.file.attachment.destroy!
      get download_document_attachment_path(attachment)
      expect(response).to redirect_to(expense_path(expense))
      follow_redirect!
      expect(response.body).to include("Document attachment data is missing.")
    end

    it "renders locked state on expense show when period is closed" do
      attachment = create(:document_attachment, entity: entity, attachable: expense, category: "receipt")
      entity.update!(books_closed_through: Date.new(2025, 12, 31))

      get expense_path(expense)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(attachment.filename)
      expect(response.body).to include("Locked")
    end
  end

  describe "DELETE /document_attachments/:id" do
    it "deletes unlocked attachments and blocks deletion in closed periods" do
      attachment = create(:document_attachment, entity: entity, attachable: expense, category: "receipt")

      entity.update!(books_closed_through: Date.new(2025, 12, 31))
      expect {
        delete document_attachment_path(attachment)
      }.not_to change(DocumentAttachment, :count)
      expect(response).to redirect_to(expense_path(expense))
      follow_redirect!
      expect(response.body).to include("accounting period is closed")

      entity.update!(books_closed_through: nil)
      expect {
        delete document_attachment_path(attachment)
      }.to change(DocumentAttachment, :count).by(-1)
      expect(response).to redirect_to(expense_path(expense))
      follow_redirect!
      expect(response.body).to include("Document deleted.")
    end
  end

  describe "cross-entity isolation" do
    let(:other_user) { create(:user) }
    let(:other_entity) { other_user.default_entity }
    let(:other_property) { create(:property, entity: other_entity) }
    let(:other_expense) { create(:expense, entity: other_entity, property: other_property) }
    let(:other_attachment) { create(:document_attachment, entity: other_entity, attachable: other_expense, category: "receipt") }

    it "returns 404 when uploading to, downloading, or deleting another entity's attachment" do
      post expense_document_attachments_path(other_expense), params: {
        document_attachment: { file: pdf_upload, category: "receipt" }
      }
      expect(response).to have_http_status(:not_found)

      get download_document_attachment_path(other_attachment)
      expect(response).to have_http_status(:not_found)

      delete document_attachment_path(other_attachment)
      expect(response).to have_http_status(:not_found)
    end
  end
end
