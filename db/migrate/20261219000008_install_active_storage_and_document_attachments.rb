class InstallActiveStorageAndDocumentAttachments < ActiveRecord::Migration[8.1]
  ATTACHABLE_TYPES = %w[Expense Tenancy Property].freeze
  CATEGORIES = %w[receipt invoice lease_agreement lease_addendum insurance_policy tax_bill form_1098 other].freeze

  def change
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

    remove_column :source_documents, :attachment_file, :binary, null: false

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
end
