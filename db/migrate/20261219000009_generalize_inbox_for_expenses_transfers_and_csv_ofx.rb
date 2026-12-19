class GeneralizeInboxForExpensesTransfersAndCsvOfx < ActiveRecord::Migration[8.1]
  NEW_KINDS = %w[
    unknown
    tenant_receipt
    security_deposit
    security_deposit_received
    security_deposit_refunded
    expense
    transfer
    ignored
  ].freeze

  OLD_KINDS = %w[unknown tenant_receipt security_deposit].freeze

  NEW_STATUSES = %w[pending matched unmatched ambiguous confirmed failed ignored].freeze
  OLD_STATUSES = %w[pending matched unmatched ambiguous confirmed failed].freeze

  def up
    add_reference :source_documents, :payment_account, foreign_key: { to_table: :accounts }, null: true

    add_column :imported_transactions, :direction, :string, null: false, default: "inflow"
    add_reference :imported_transactions, :matched_property, foreign_key: { to_table: :properties }, null: true
    add_reference :imported_transactions, :matched_rentable_unit, foreign_key: { to_table: :rentable_units }, null: true
    add_reference :imported_transactions, :payment_account, foreign_key: { to_table: :accounts }, null: true
    add_reference :imported_transactions, :counterparty_account, foreign_key: { to_table: :accounts }, null: true
    add_column :imported_transactions, :suggested_expense_kind, :string
    add_column :imported_transactions, :vendor_name, :string
    add_column :imported_transactions, :description, :string
    add_column :imported_transactions, :dismissed_at, :datetime

    remove_check_constraint :imported_transactions, name: "imported_transactions_kind_check"
    remove_check_constraint :imported_transactions, name: "imported_transactions_status_check"
    remove_check_constraint :imported_transactions, name: "imported_transactions_confirmed_source_check"

    add_check_constraint :imported_transactions,
                         "direction IN ('inflow', 'outflow')",
                         name: "chk_imported_transactions_direction"
    add_check_constraint :imported_transactions,
                         "transaction_kind IN (#{NEW_KINDS.map { |k| "'#{k}'" }.join(', ')})",
                         name: "imported_transactions_kind_check"
    add_check_constraint :imported_transactions,
                         "status IN (#{NEW_STATUSES.map { |s| "'#{s}'" }.join(', ')})",
                         name: "imported_transactions_status_check"
    add_check_constraint :imported_transactions,
                         "((status = 'confirmed' AND confirmed_source_type IN ('Receipt', 'SecurityDepositTransaction', 'Expense', 'Transfer') AND confirmed_source_id IS NOT NULL) OR (status <> 'confirmed' AND confirmed_source_type IS NULL AND confirmed_source_id IS NULL))",
                         name: "imported_transactions_confirmed_source_check"

    create_table :vendor_rules do |t|
      t.references :entity, null: false, foreign_key: true
      t.string :match_pattern, null: false
      t.string :vendor_name
      t.references :property, foreign_key: true, null: true
      t.references :rentable_unit, foreign_key: true, null: true
      t.string :expense_kind, null: false
      t.timestamps
    end

    add_index :vendor_rules, [ :entity_id, :match_pattern ], unique: true
  end

  def down
    drop_table :vendor_rules

    remove_check_constraint :imported_transactions, name: "imported_transactions_confirmed_source_check"
    remove_check_constraint :imported_transactions, name: "imported_transactions_status_check"
    remove_check_constraint :imported_transactions, name: "imported_transactions_kind_check"
    remove_check_constraint :imported_transactions, name: "chk_imported_transactions_direction"

    add_check_constraint :imported_transactions,
                         "transaction_kind IN (#{OLD_KINDS.map { |k| "'#{k}'" }.join(', ')})",
                         name: "imported_transactions_kind_check"
    add_check_constraint :imported_transactions,
                         "status IN (#{OLD_STATUSES.map { |s| "'#{s}'" }.join(', ')})",
                         name: "imported_transactions_status_check"
    add_check_constraint :imported_transactions,
                         "((status = 'confirmed' AND confirmed_source_type IS NOT NULL AND confirmed_source_id IS NOT NULL) OR (status <> 'confirmed' AND confirmed_source_type IS NULL AND confirmed_source_id IS NULL))",
                         name: "imported_transactions_confirmed_source_check"

    remove_column :imported_transactions, :dismissed_at
    remove_column :imported_transactions, :description
    remove_column :imported_transactions, :vendor_name
    remove_column :imported_transactions, :suggested_expense_kind
    remove_reference :imported_transactions, :counterparty_account, foreign_key: { to_table: :accounts }
    remove_reference :imported_transactions, :payment_account, foreign_key: { to_table: :accounts }
    remove_reference :imported_transactions, :matched_rentable_unit, foreign_key: { to_table: :rentable_units }
    remove_reference :imported_transactions, :matched_property, foreign_key: { to_table: :properties }
    remove_column :imported_transactions, :direction

    remove_reference :source_documents, :payment_account, foreign_key: { to_table: :accounts }
  end
end
