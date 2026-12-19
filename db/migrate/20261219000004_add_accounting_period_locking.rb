class AddAccountingPeriodLocking < ActiveRecord::Migration[8.1]
  def change
    add_column :entities, :books_closed_through, :date

    create_table :accounting_period_events do |t|
      t.references :entity, null: false, foreign_key: true
      t.references :performed_by, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :action, null: false
      t.date :previous_closed_through
      t.date :closed_through
      t.text :reason
      t.timestamptz :created_at, null: false

      t.index %i[entity_id created_at], name: "idx_accounting_period_events_entity_created_at"
    end

    add_check_constraint :accounting_period_events,
      "action IN ('close', 'reopen')",
      name: "check_accounting_period_events_action"
  end
end
