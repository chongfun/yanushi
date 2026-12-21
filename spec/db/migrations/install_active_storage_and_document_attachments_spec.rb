require "rails_helper"
require Rails.root.join("db/migrate/20261219000008_install_active_storage_and_document_attachments")

RSpec.describe InstallActiveStorageAndDocumentAttachments do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new.tap { |m| m.verbose = false } }
  let(:entity) { create(:entity) }
  let(:file_bytes) { "%PDF-1.4\n\x00\xFFlegacy statement bytes".b }

  # Recreate the pre-migration column inside the example's transaction so the
  # backfill can run against a legacy-shaped row; the transaction rolls it back.
  before do
    connection.add_column :source_documents, :attachment_file, :binary
    described_class::MigrationSourceDocument.reset_column_information
  end

  after do
    described_class::MigrationSourceDocument.reset_column_information
  end

  def insert_legacy_source_document(bytes, filename: "statement.pdf")
    described_class::MigrationSourceDocument.insert!(
      {
        entity_id: entity.id,
        attachment_file: bytes,
        attachment_filename: filename,
        attachment_content_type: "application/pdf",
        attachment_sha256: Digest::SHA256.hexdigest(bytes),
        document_type: "unknown",
        status: "success",
        created_at: Time.current,
        updated_at: Time.current
      },
      returning: :id
    ).rows.first.first
  end

  def attached_blob_for(source_document_id)
    attachment = ActiveStorage::Attachment.find_by!(
      record_type: "SourceDocument", record_id: source_document_id, name: "file"
    )
    attachment.blob
  end

  it "copies each stored file into an Active Storage blob attached to its source document" do
    document_id = insert_legacy_source_document(file_bytes)

    migration.send(:copy_source_document_files_to_active_storage)

    blob = attached_blob_for(document_id)
    expect(blob.download.b).to eq(file_bytes)
    expect(blob.filename.to_s).to eq("statement.pdf")
    expect(blob.content_type).to eq("application/pdf")
    expect(blob.byte_size).to eq(file_bytes.bytesize)
  end

  it "aborts without attaching anything when a stored file is empty" do
    insert_legacy_source_document(file_bytes)
    insert_legacy_source_document("".b, filename: "empty.pdf")

    # Migrations run in a transaction; a savepoint stands in for it here.
    expect {
      ActiveRecord::Base.transaction(requires_new: true) do
        migration.send(:copy_source_document_files_to_active_storage)
      end
    }.to raise_error(RuntimeError, /has no stored file bytes/)
    expect(ActiveStorage::Attachment.where(record_type: "SourceDocument")).to be_empty
  end

  it "copies attached files back into attachment_file when rolled back" do
    document_id = insert_legacy_source_document(file_bytes)
    migration.send(:copy_source_document_files_to_active_storage)
    described_class::MigrationSourceDocument.where(id: document_id).update_all(attachment_file: nil)

    migration.send(:copy_active_storage_files_to_source_documents)

    restored = described_class::MigrationSourceDocument.where(id: document_id).pick(:attachment_file)
    expect(restored.b).to eq(file_bytes)
  end
end
