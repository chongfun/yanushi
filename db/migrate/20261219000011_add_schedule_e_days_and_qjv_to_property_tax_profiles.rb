class AddScheduleEDaysAndQjvToPropertyTaxProfiles < ActiveRecord::Migration[8.1]
  def change
    change_table :property_tax_profiles, bulk: true do |t|
      t.integer :fair_rental_days
      t.integer :personal_use_days
      t.boolean :qjv, default: false, null: false
    end

    add_check_constraint :property_tax_profiles,
                         "fair_rental_days IS NULL OR (fair_rental_days >= 0 AND fair_rental_days <= 366)",
                         name: "chk_property_tax_profiles_fair_rental_days_range"
    add_check_constraint :property_tax_profiles,
                         "personal_use_days IS NULL OR (personal_use_days >= 0 AND personal_use_days <= 366)",
                         name: "chk_property_tax_profiles_personal_use_days_range"
  end
end
