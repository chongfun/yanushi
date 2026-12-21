class InstallActiveStorageAndDocumentAttachments < ActiveRecord::Migration[8.1]
  ATTACHABLE_TYPES = %w[Expense Tenancy Property].freeze
  CATEGORIES = %w[receipt invoice lease_agreement lease_addendum insurance_policy tax_bill form_1098 other].freeze
  SOURCE_DOCUMENT_RECORD_TYPE = "SourceDocument".freeze
  SOURCE_DOCUMENT_ATTACHMENT_NAME = "file".freeze

  # Minimal model so the backfill does not depend on the application's SourceDocument
  # class, which no longer knows about the attachment_file column.
  class MigrationSourceDocument < ActiveRecord::Base
    self.table_name = "source_documents"
  end

  def up
    create_active_storage_tables
    copy_source_document_files_to_active_storage
    remove_column :source_documents, :attachment_file
    create_document_attachments
  end

  def down
    drop_table :document_attachments
    add_column :source_documents, :attachment_file, :binary
    copy_active_storage_files_to_source_documents
    change_column_null :source_documents, :attachment_file, false
    drop_table :active_storage_variant_records
    drop_table :active_storage_attachments
    drop_table :active_storage_blobs
  end

  private

    def create_active_storage_tables
      create_table :active_storage_blobs do |t|
        t.string :key, null: false
        t.string :filename, null: false
        t.string :content_type
        t.text :metadata
        t.string :service_name, null: false
        t.bigint :byte_size, null: false
        t.string :checksum
        t.datetime :created_at, null: false

        t.index [ :key ], unique: true
      end

      create_table :active_storage_attachments do |t|
        t.string :name, null: false
        t.references :record, null: false, polymorphic: true, index: false
        t.references :blob, null: false

        t.datetime :created_at, null: false

        t.index [ :record_type, :record_id, :name, :blob_id ],
                name: :index_active_storage_attachments_uniqueness,
                unique: true
        t.foreign_key :active_storage_blobs, column: :blob_id
      end

      create_table :active_storage_variant_records do |t|
        t.belongs_to :blob, null: false, index: false
        t.string :variation_digest, null: false

        t.index [ :blob_id, :variation_digest ],
                name: :index_active_storage_variant_records_uniqueness,
                unique: true
        t.foreign_key :active_storage_blobs, column: :blob_id
      end
    end

    def create_document_attachments
      create_table :document_attachments do |t|
        t.references :entity, null: false, foreign_key: true
        t.references :attachable, null: false, polymorphic: true
        t.string :category, null: false, default: "other"
        t.string :description
        t.integer :tax_year
        t.string :filename, null: false
        t.string :content_type, null: false
        t.bigint :byte_size, null: false
        t.string :sha256, null: false
        t.timestamps
      end

      add_index :document_attachments, [ :entity_id, :attachable_type, :attachable_id ],
                name: :index_document_attachments_on_entity_and_attachable

      attachable_sql = ATTACHABLE_TYPES.map { |t| "'#{t}'" }.join(", ")
      category_sql = CATEGORIES.map { |c| "'#{c}'" }.join(", ")

      add_check_constraint :document_attachments, "byte_size > 0",
                           name: "chk_document_attachments_byte_size_positive"
      add_check_constraint :document_attachments, "attachable_type IN (#{attachable_sql})",
                           name: "chk_document_attachments_attachable_type"
      add_check_constraint :document_attachments, "category IN (#{category_sql})",
                           name: "chk_document_attachments_category"
      add_check_constraint :document_attachments, "tax_year IS NULL OR (tax_year >= 1900 AND tax_year <= 2200)",
                           name: "chk_document_attachments_tax_year_range"
    end

    # Copies every stored attachment_file into an Active Storage blob attached to its
    # source document, and checks the stored copy byte-for-byte before the original
    # column is dropped. Any failure aborts the migration and removes the files it
    # had already uploaded, so the original column is never dropped with bytes lost.
    def copy_source_document_files_to_active_storage
      MigrationSourceDocument.reset_column_information
      uploaded_blobs = []

      say_with_time "Copying source document files into Active Storage" do
        MigrationSourceDocument
          .select(:id, :attachment_filename, :attachment_content_type)
          .find_each(batch_size: 100) do |document|
            bytes = MigrationSourceDocument.where(id: document.id).pick(:attachment_file)
            blob = upload_verified_blob(document, bytes.to_s.b)
            uploaded_blobs << blob
            attach_blob_to_source_document(document.id, blob.id)
          end

        uploaded_blobs.size
      end
    rescue StandardError
      uploaded_blobs.each { |blob| blob.service.delete(blob.key) }
      raise
    end

    def upload_verified_blob(document, bytes)
      if bytes.empty?
        raise "SourceDocument #{document.id} has no stored file bytes; " \
              "restore its attachment_file before running this migration"
      end

      blob = ActiveStorage::Blob.create_and_upload!(
        io: StringIO.new(bytes),
        filename: document.attachment_filename.presence || "source-document-#{document.id}",
        content_type: document.attachment_content_type,
        identify: false
      )

      unless blob.download.b == bytes
        blob.service.delete(blob.key)
        raise "SourceDocument #{document.id}: the copy in Active Storage does not match the stored file"
      end

      blob
    end

    def attach_blob_to_source_document(source_document_id, blob_id)
      execute(<<~SQL.squish)
        INSERT INTO active_storage_attachments (name, record_type, record_id, blob_id, created_at)
        VALUES (
          #{quote(SOURCE_DOCUMENT_ATTACHMENT_NAME)},
          #{quote(SOURCE_DOCUMENT_RECORD_TYPE)},
          #{quote(source_document_id)},
          #{quote(blob_id)},
          CURRENT_TIMESTAMP
        )
      SQL
    end

    def copy_active_storage_files_to_source_documents
      MigrationSourceDocument.reset_column_information

      say_with_time "Copying source document files back out of Active Storage" do
        attachments = select_rows(<<~SQL.squish)
          SELECT record_id, blob_id FROM active_storage_attachments
          WHERE record_type = #{quote(SOURCE_DOCUMENT_RECORD_TYPE)}
            AND name = #{quote(SOURCE_DOCUMENT_ATTACHMENT_NAME)}
        SQL

        attachments.each do |source_document_id, blob_id|
          bytes = ActiveStorage::Blob.find(blob_id).download
          MigrationSourceDocument.where(id: source_document_id).update_all(attachment_file: bytes)
        end

        attachments.size
      end
    end

    def quote(value)
      connection.quote(value)
    end
end
