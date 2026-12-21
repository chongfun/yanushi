class ScopeStatementReferencesAndNullifyInboxAllocations < ActiveRecord::Migration[8.1]
  STATEMENT_SOURCES_SQL = "('csv_upload', 'ofx_upload')".freeze
  REFERENCE_PRESENT_SQL = "payment_method IS NOT NULL AND external_reference IS NOT NULL".freeze

  def up
    # Statement references (OFX FITIDs, CSV reference or check numbers) are only
    # unique within one financial account, so scope them by account. Receipt
    # references from other sources keep their entity-wide identity.
    remove_index :imported_transactions, name: "idx_imported_txns_entity_src_method_ext_ref"
    add_index :imported_transactions,
              [ :entity_id, :source, :payment_method, :external_reference ],
              unique: true,
              name: "idx_imported_txns_entity_src_method_ext_ref",
              where: "#{REFERENCE_PRESENT_SQL} AND source NOT IN #{STATEMENT_SOURCES_SQL}"
    add_index :imported_transactions,
              [ :entity_id, :source, :payment_method, :payment_account_id, :external_reference ],
              unique: true,
              nulls_not_distinct: true,
              name: "idx_imported_txns_statement_account_ext_ref",
              where: "#{REFERENCE_PRESENT_SQL} AND source IN #{STATEMENT_SOURCES_SQL}"

    # Receipts confirmed from those statements carry the same references, so
    # receipt references are unique per payment account too.
    remove_index :receipts, name: "index_receipts_on_entity_method_external_ref_active"
    add_index :receipts,
              [ :entity_id, :payment_method, :payment_account_id, :external_reference ],
              unique: true,
              nulls_not_distinct: true,
              name: "index_receipts_on_entity_method_account_external_ref_active",
              where: "external_reference IS NOT NULL AND voided_at IS NULL"

    # A property or unit picked on an unconfirmed inbox row, or on a vendor
    # rule, must not block deleting that property or unit.
    replace_foreign_key :imported_transactions, :properties, column: :matched_property_id, on_delete: :nullify
    replace_foreign_key :imported_transactions, :rentable_units, column: :matched_rentable_unit_id, on_delete: :nullify
    replace_foreign_key :vendor_rules, :properties, column: :property_id, on_delete: :nullify
    replace_foreign_key :vendor_rules, :rentable_units, column: :rentable_unit_id, on_delete: :nullify
  end

  def down
    replace_foreign_key :vendor_rules, :rentable_units, column: :rentable_unit_id, on_delete: nil
    replace_foreign_key :vendor_rules, :properties, column: :property_id, on_delete: nil
    replace_foreign_key :imported_transactions, :rentable_units, column: :matched_rentable_unit_id, on_delete: nil
    replace_foreign_key :imported_transactions, :properties, column: :matched_property_id, on_delete: nil

    remove_index :receipts, name: "index_receipts_on_entity_method_account_external_ref_active"
    add_index :receipts,
              [ :entity_id, :payment_method, :external_reference ],
              unique: true,
              name: "index_receipts_on_entity_method_external_ref_active",
              where: "external_reference IS NOT NULL AND voided_at IS NULL"

    remove_index :imported_transactions, name: "idx_imported_txns_statement_account_ext_ref"
    remove_index :imported_transactions, name: "idx_imported_txns_entity_src_method_ext_ref"
    add_index :imported_transactions,
              [ :entity_id, :source, :payment_method, :external_reference ],
              unique: true,
              name: "idx_imported_txns_entity_src_method_ext_ref",
              where: REFERENCE_PRESENT_SQL
  end

  private

    def replace_foreign_key(from_table, to_table, column:, on_delete:)
      remove_foreign_key from_table, to_table, column: column
      add_foreign_key from_table, to_table, column: column, on_delete: on_delete
    end
end
