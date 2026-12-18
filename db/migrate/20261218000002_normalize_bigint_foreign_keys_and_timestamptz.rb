class NormalizeBigintForeignKeysAndTimestamptz < ActiveRecord::Migration[8.1]
  BIGINT_FOREIGN_KEYS = [
    %i[expenses property_id],
    %i[parties user_id],
    %i[properties user_id],
    %i[sessions user_id],
    %i[tenancy_parties party_id],
    %i[tenancy_parties tenancy_id]
  ].freeze

  TIMESTAMP_COLUMNS = {
    accounts: %i[created_at updated_at],
    charge_waivers: %i[posted_at voided_at created_at updated_at],
    charges: %i[created_at posted_at updated_at voided_at],
    expenses: %i[created_at posted_at updated_at voided_at],
    imported_transactions: %i[created_at updated_at],
    journal_entries: %i[created_at posted_at],
    parties: %i[created_at updated_at],
    party_aliases: %i[created_at updated_at],
    postings: %i[created_at],
    properties: %i[created_at updated_at],
    property_tax_profiles: %i[created_at updated_at],
    property_tax_review_resolutions: %i[created_at updated_at],
    receipts: %i[created_at posted_at updated_at voided_at],
    rent_terms: %i[created_at updated_at],
    rentable_units: %i[created_at updated_at],
    security_deposit_transactions: %i[created_at posted_at updated_at voided_at],
    security_deposits: %i[created_at updated_at],
    sessions: %i[created_at updated_at],
    source_documents: %i[created_at updated_at],
    tenancies: %i[created_at updated_at],
    tenancy_parties: %i[created_at updated_at],
    users: %i[created_at updated_at]
  }.freeze

  def up
    BIGINT_FOREIGN_KEYS.each do |table, column|
      change_column table, column, :bigint
    end

    TIMESTAMP_COLUMNS.each do |table, columns|
      quoted_table = quote_table_name(table)
      alters = columns.map do |column|
        quoted_col = quote_column_name(column)
        "ALTER COLUMN #{quoted_col} TYPE timestamptz(6) USING #{quoted_col} AT TIME ZONE 'UTC'"
      end
      execute "ALTER TABLE #{quoted_table} #{alters.join(', ')}"
    end
  end

  def down
    TIMESTAMP_COLUMNS.each do |table, columns|
      target_cols = table == :receipts ? %i[created_at updated_at] : columns
      quoted_table = quote_table_name(table)
      alters = target_cols.map do |column|
        quoted_col = quote_column_name(column)
        "ALTER COLUMN #{quoted_col} TYPE timestamp(6) USING #{quoted_col} AT TIME ZONE 'UTC'"
      end
      execute "ALTER TABLE #{quoted_table} #{alters.join(', ')}"

      if table == :receipts
        execute "ALTER TABLE \"receipts\" ALTER COLUMN \"posted_at\" TYPE timestamptz, ALTER COLUMN \"voided_at\" TYPE timestamptz"
      end
    end

    BIGINT_FOREIGN_KEYS.each do |table, column|
      change_column table, column, :integer
    end
  end
end
