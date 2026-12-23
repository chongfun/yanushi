class RemoveRedundantIndexes < ActiveRecord::Migration[8.1]
  # Each of these is the leading column of a wider index on the same table, so
  # Postgres can use the wider index for the same lookups and foreign key checks.
  PREFIXES_OF_WIDER_INDEXES = [
    [ :accounting_period_events, :entity_id ],
    [ :accounts, :entity_id ],
    [ :capital_assets, :entity_id ],
    [ :capital_assets, :property_id ],
    [ :document_attachments, :entity_id ],
    [ :expense_lines, :expense_id ],
    [ :expenses, :property_id ],
    [ :journal_entries, :entity_id ],
    [ :memberships, :user_id ],
    [ :parties, :entity_id ],
    [ :party_aliases, :party_id ],
    [ :postings, :account_id ],
    [ :postings, :property_id ],
    [ :postings, :tenancy_id ],
    [ :property_tax_profiles, :property_id ],
    [ :property_tax_review_resolutions, :property_id ],
    [ :rent_terms, :tenancy_id ],
    [ :security_deposit_transactions, :security_deposit_id ],
    [ :source_documents, :entity_id ],
    [ :tenancy_parties, :tenancy_id ],
    [ :tenant_portal_accesses, :user_id ],
    [ :transfers, :entity_id ],
    [ :vendor_rules, :entity_id ]
  ].freeze

  # Each of these repeats a unique partial index WHERE superseded_by_id IS NOT
  # NULL. An equality lookup can only match those rows, so it can use that index.
  COVERED_BY_PARTIAL_UNIQUE_INDEXES = [
    [ :expenses, :superseded_by_id ],
    [ :receipts, :superseded_by_id ],
    [ :security_deposit_transactions, :superseded_by_id ]
  ].freeze

  def change
    (PREFIXES_OF_WIDER_INDEXES + COVERED_BY_PARTIAL_UNIQUE_INDEXES).each do |table, column|
      remove_index table, column, name: "index_#{table}_on_#{column}"
    end
  end
end
