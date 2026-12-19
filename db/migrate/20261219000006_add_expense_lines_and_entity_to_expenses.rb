class AddExpenseLinesAndEntityToExpenses < ActiveRecord::Migration[8.1]
  LINE_KINDS = %w[
    advertising
    auto_and_travel
    cleaning_and_maintenance
    commissions
    insurance
    legal_and_professional
    management
    mortgage_interest
    other_interest
    repairs
    supplies
    taxes
    utilities
    other
    mortgage_principal
    escrow_funding
  ].freeze

  def up
    add_reference :expenses, :entity, null: true, foreign_key: { on_delete: :restrict }

    execute <<~SQL.squish
      UPDATE expenses
      SET entity_id = properties.entity_id
      FROM properties
      WHERE expenses.property_id = properties.id
    SQL

    change_column_null :expenses, :entity_id, false
    change_column_null :expenses, :property_id, true
    change_column_null :expenses, :expense_kind, true

    create_table :expense_lines do |t|
      t.references :expense, null: false, foreign_key: { on_delete: :cascade }
      t.references :property, null: false, foreign_key: { on_delete: :restrict }
      t.references :rentable_unit, null: true, foreign_key: { on_delete: :restrict }
      t.string :line_kind, null: false
      t.bigint :amount_cents, null: false
      t.string :memo
      t.integer :position, null: false, default: 0
      t.timestamps
    end

    add_index :expense_lines, %i[expense_id position]
    add_check_constraint :expense_lines, "amount_cents > 0", name: "expense_lines_amount_cents_positive"
    quoted_kinds = LINE_KINDS.map { |k| connection.quote(k) }.join(", ")
    add_check_constraint :expense_lines, "line_kind IN (#{quoted_kinds})", name: "expense_lines_line_kind_valid"

    execute <<~SQL.squish
      INSERT INTO expense_lines (
        expense_id, property_id, rentable_unit_id, line_kind, amount_cents, memo, position, created_at, updated_at
      )
      SELECT
        id, property_id, rentable_unit_id, expense_kind, amount_cents, description, 0, created_at, updated_at
      FROM expenses
      WHERE property_id IS NOT NULL AND expense_kind IS NOT NULL
    SQL

    execute <<~SQL.squish
      INSERT INTO accounts (entity_id, key, name, account_type, account_subtype, active, created_at, updated_at)
      SELECT id, 'mortgage_payable', 'Mortgage Payable', 'liability', 'system', TRUE, NOW(), NOW()
      FROM entities
      ON CONFLICT (entity_id, key) DO NOTHING
    SQL

    execute <<~SQL.squish
      INSERT INTO accounts (entity_id, key, name, account_type, account_subtype, active, created_at, updated_at)
      SELECT id, 'escrow_asset', 'Lender Escrow', 'asset', 'system', TRUE, NOW(), NOW()
      FROM entities
      ON CONFLICT (entity_id, key) DO NOTHING
    SQL
  end

  def down
    drop_table :expense_lines

    execute <<~SQL.squish
      DELETE FROM accounts
      WHERE key IN ('mortgage_payable', 'escrow_asset')
        AND NOT EXISTS (SELECT 1 FROM postings WHERE postings.account_id = accounts.id)
    SQL

    change_column_null :expenses, :expense_kind, false
    change_column_null :expenses, :property_id, false
    remove_reference :expenses, :entity, foreign_key: true
  end
end
