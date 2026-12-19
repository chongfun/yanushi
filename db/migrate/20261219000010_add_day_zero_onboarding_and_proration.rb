class AddDayZeroOnboardingAndProration < ActiveRecord::Migration[8.1]
  PRORATION_METHODS = %w[none actual_days thirty_day].freeze

  def change
    add_column :tenancies, :billing_start_date, :date
    add_check_constraint :tenancies,
                         "billing_start_date IS NULL OR billing_start_date >= commencement_date",
                         name: "chk_tenancies_billing_start_after_commencement"
    add_check_constraint :tenancies,
                         "billing_start_date IS NULL OR termination_date IS NULL OR billing_start_date <= termination_date",
                         name: "chk_tenancies_billing_start_before_termination"

    add_column :rent_terms, :proration_method, :string, null: false, default: "none"
    add_check_constraint :rent_terms,
                         "proration_method IN (#{PRORATION_METHODS.map { |m| "'#{m}'" }.join(', ')})",
                         name: "chk_rent_terms_proration_method"

    create_table :opening_balances do |t|
      t.references :entity, null: false, foreign_key: true
      t.references :account, null: false, foreign_key: true
      t.string :direction, null: false
      t.bigint :amount_cents, null: false
      t.date :occurred_on, null: false
      t.references :property, foreign_key: true, null: true
      t.references :rentable_unit, foreign_key: true, null: true
      t.references :tenancy, foreign_key: true, null: true
      t.references :party, foreign_key: true, null: true
      t.string :memo
      t.datetime :posted_at
      t.datetime :voided_at
      t.timestamps
    end

    add_check_constraint :opening_balances,
                         "direction IN ('debit', 'credit')",
                         name: "chk_opening_balances_direction"
    add_check_constraint :opening_balances,
                         "amount_cents > 0",
                         name: "chk_opening_balances_amount_positive"
  end
end
