class AddCapitalAssetsAndDepreciation < ActiveRecord::Migration[8.1]
  ASSET_CLASSES = %w[
    residential_building
    commercial_building
    land_improvement
    appliance_equipment
    furniture_fixtures
    other
  ].freeze

  def up
    create_table :capital_assets do |t|
      t.references :entity, null: false, foreign_key: { on_delete: :restrict }
      t.references :property, null: false, foreign_key: { on_delete: :restrict }
      t.references :rentable_unit, null: true, foreign_key: { on_delete: :restrict }
      t.references :payment_account, null: false, foreign_key: { to_table: :accounts, on_delete: :restrict }
      t.string :description, null: false
      t.string :asset_class, null: false
      t.date :placed_in_service_on, null: false
      t.date :disposed_on
      t.bigint :cost_cents, null: false
      t.bigint :land_basis_cents, null: false, default: 0
      t.bigint :depreciable_basis_cents, null: false
      t.integer :recovery_years_tenths, null: false
      t.string :vendor_name
      t.string :external_reference
      t.datetime :posted_at
      t.datetime :voided_at
      t.references :superseded_by, null: true, foreign_key: { to_table: :capital_assets }
      t.timestamps
    end

    add_index :capital_assets, %i[entity_id placed_in_service_on]
    add_index :capital_assets, %i[property_id voided_at]
    add_check_constraint :capital_assets, "cost_cents > 0", name: "capital_assets_cost_cents_positive"
    add_check_constraint :capital_assets, "land_basis_cents >= 0", name: "capital_assets_land_basis_nonnegative"
    add_check_constraint :capital_assets, "depreciable_basis_cents >= 0 AND depreciable_basis_cents <= cost_cents", name: "capital_assets_depreciable_basis_valid"
    add_check_constraint :capital_assets, "recovery_years_tenths > 0", name: "capital_assets_recovery_years_positive"
    quoted_classes = ASSET_CLASSES.map { |c| connection.quote(c) }.join(", ")
    add_check_constraint :capital_assets, "asset_class IN (#{quoted_classes})", name: "capital_assets_asset_class_valid"

    create_table :depreciation_entries do |t|
      t.references :entity, null: false, foreign_key: { on_delete: :restrict }
      t.references :capital_asset, null: false, foreign_key: { on_delete: :restrict }
      t.integer :tax_year, null: false
      t.bigint :amount_cents, null: false
      t.date :occurred_on, null: false
      t.string :memo
      t.datetime :posted_at
      t.datetime :voided_at
      t.references :superseded_by, null: true, foreign_key: { to_table: :depreciation_entries }
      t.timestamps
    end

    add_index :depreciation_entries, %i[capital_asset_id tax_year],
              unique: true,
              where: "voided_at IS NULL",
              name: "index_depreciation_entries_unique_active_per_year"
    add_check_constraint :depreciation_entries, "amount_cents > 0", name: "depreciation_entries_amount_cents_positive"
    add_check_constraint :depreciation_entries, "tax_year BETWEEN 1900 AND 2200", name: "depreciation_entries_tax_year_valid"

    execute <<~SQL.squish
      INSERT INTO accounts (entity_id, key, name, account_type, account_subtype, active, created_at, updated_at)
      SELECT id, 'fixed_assets', 'Fixed Assets', 'asset', 'system', TRUE, NOW(), NOW()
      FROM entities
      ON CONFLICT (entity_id, key) DO NOTHING
    SQL

    execute <<~SQL.squish
      INSERT INTO accounts (entity_id, key, name, account_type, account_subtype, active, created_at, updated_at)
      SELECT id, 'accumulated_depreciation', 'Accumulated Depreciation', 'asset', 'system', TRUE, NOW(), NOW()
      FROM entities
      ON CONFLICT (entity_id, key) DO NOTHING
    SQL

    execute <<~SQL.squish
      INSERT INTO accounts (entity_id, key, name, account_type, account_subtype, active, created_at, updated_at)
      SELECT id, 'expense_depreciation', 'Depreciation Expense', 'expense', 'system', TRUE, NOW(), NOW()
      FROM entities
      ON CONFLICT (entity_id, key) DO NOTHING
    SQL
  end

  def down
    drop_table :depreciation_entries
    drop_table :capital_assets

    execute <<~SQL.squish
      DELETE FROM accounts
      WHERE key IN ('fixed_assets', 'accumulated_depreciation', 'expense_depreciation')
        AND NOT EXISTS (SELECT 1 FROM postings WHERE postings.account_id = accounts.id)
    SQL
  end
end
