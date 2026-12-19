class AddFinancialAccountsAndTransfers < ActiveRecord::Migration[8.1]
  def change
    add_column :accounts, :account_subtype, :string, null: false, default: "system"
    add_column :accounts, :institution_name, :string
    add_column :accounts, :last_four, :string

    reversible do |dir|
      dir.up do
        execute <<~SQL
          UPDATE accounts
          SET account_subtype = 'operating_cash'
          WHERE key = 'cash'
        SQL
      end
    end

    add_check_constraint :accounts,
      "account_subtype IN ('system', 'operating_cash', 'escrow_cash', 'credit_card')",
      name: "check_accounts_account_subtype"

    add_check_constraint :accounts,
      "(account_subtype IN ('operating_cash', 'escrow_cash') AND account_type = 'asset') OR " \
      "(account_subtype = 'credit_card' AND account_type = 'liability') OR " \
      "(account_subtype = 'system')",
      name: "check_accounts_subtype_matches_type"

    add_reference :receipts, :payment_account, null: true, foreign_key: { to_table: :accounts, on_delete: :restrict }
    add_reference :expenses, :payment_account, null: true, foreign_key: { to_table: :accounts, on_delete: :restrict }
    add_reference :security_deposit_transactions, :payment_account, null: true, foreign_key: { to_table: :accounts, on_delete: :restrict }

    reversible do |dir|
      dir.up do
        execute <<~SQL
          UPDATE receipts
          SET payment_account_id = accounts.id
          FROM accounts
          WHERE accounts.entity_id = receipts.entity_id
            AND accounts.key = 'cash'
            AND receipts.payment_account_id IS NULL;

          UPDATE expenses
          SET payment_account_id = accounts.id
          FROM properties
          JOIN accounts ON accounts.entity_id = properties.entity_id AND accounts.key = 'cash'
          WHERE properties.id = expenses.property_id
            AND expenses.payment_account_id IS NULL;

          UPDATE security_deposit_transactions
          SET payment_account_id = accounts.id
          FROM security_deposits
          JOIN tenancies ON tenancies.id = security_deposits.tenancy_id
          JOIN rentable_units ON rentable_units.id = tenancies.rentable_unit_id
          JOIN properties ON properties.id = rentable_units.property_id
          JOIN accounts ON accounts.entity_id = properties.entity_id AND accounts.key = 'cash'
          WHERE security_deposits.id = security_deposit_transactions.security_deposit_id
            AND security_deposit_transactions.transaction_kind IN ('received', 'refunded')
            AND security_deposit_transactions.payment_account_id IS NULL;
        SQL
      end
    end

    change_column_null :receipts, :payment_account_id, false
    change_column_null :expenses, :payment_account_id, false

    create_table :transfers do |t|
      t.references :entity, null: false, foreign_key: true
      t.references :from_account, null: false, foreign_key: { to_table: :accounts, on_delete: :restrict }
      t.references :to_account, null: false, foreign_key: { to_table: :accounts, on_delete: :restrict }
      t.bigint :amount_cents, null: false
      t.date :occurred_on, null: false
      t.text :memo
      t.string :external_reference
      t.timestamptz :posted_at
      t.timestamptz :voided_at
      t.references :superseded_by, null: true, foreign_key: { to_table: :transfers, on_delete: :nullify }
      t.timestamptz :created_at, null: false
      t.timestamptz :updated_at, null: false

      t.index %i[entity_id occurred_on], name: "idx_transfers_entity_occurred_on"
    end

    add_check_constraint :transfers, "amount_cents > 0", name: "check_transfers_amount_positive"
    add_check_constraint :transfers, "from_account_id <> to_account_id", name: "check_transfers_distinct_accounts"
  end
end
