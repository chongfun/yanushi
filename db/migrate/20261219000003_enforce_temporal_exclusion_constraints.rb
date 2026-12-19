class EnforceTemporalExclusionConstraints < ActiveRecord::Migration[8.1]
  def up
    enable_extension "btree_gist" unless extension_enabled?("btree_gist")

    add_check_constraint :tenancies,
      "termination_date IS NULL OR termination_date >= commencement_date",
      name: "check_tenancies_date_order"

    add_check_constraint :rent_terms,
      "effective_until IS NULL OR effective_until >= effective_from",
      name: "check_rent_terms_date_order"

    execute <<~SQL
      ALTER TABLE tenancies
      ADD CONSTRAINT excl_tenancies_non_overlapping_dates
      EXCLUDE USING gist (
        rentable_unit_id WITH =,
        daterange(commencement_date, termination_date, '[]') WITH &&
      );

      ALTER TABLE rent_terms
      ADD CONSTRAINT excl_rent_terms_non_overlapping_dates
      EXCLUDE USING gist (
        tenancy_id WITH =,
        daterange(effective_from, effective_until, '[]') WITH &&
      );
    SQL
  end

  def down
    execute <<~SQL
      ALTER TABLE rent_terms DROP CONSTRAINT IF EXISTS excl_rent_terms_non_overlapping_dates;
      ALTER TABLE tenancies DROP CONSTRAINT IF EXISTS excl_tenancies_non_overlapping_dates;
    SQL

    remove_check_constraint :rent_terms, name: "check_rent_terms_date_order"
    remove_check_constraint :tenancies, name: "check_tenancies_date_order"
  end
end
