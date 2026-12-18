class CreateChargeWaivers < ActiveRecord::Migration[8.1]
  def change
    create_table :charge_waivers do |t|
      t.references :charge, null: false, foreign_key: true
      t.bigint :amount_cents, null: false
      t.date :occurred_on, null: false
      t.text :memo

      t.datetime :posted_at
      t.datetime :voided_at

      t.timestamps
    end

    add_check_constraint :charge_waivers, "amount_cents > 0", name: "charge_waivers_amount_cents_positive"
    add_index :charge_waivers, :voided_at
  end
end
