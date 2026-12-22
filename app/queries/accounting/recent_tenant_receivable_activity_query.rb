module Accounting
  class RecentTenantReceivableActivityQuery
    DEFAULT_LIMIT = 5

    # periods limits the rows to entries dated within any of the given ranges.
    # Running balances still count the entries left out.
    def self.call(tenancy:, limit: DEFAULT_LIMIT, as_of: Date.current, periods: nil)
      new(tenancy: tenancy, limit: limit, as_of: as_of, periods: periods).call
    end

    def initialize(tenancy:, limit: DEFAULT_LIMIT, as_of: Date.current, periods: nil)
      @tenancy = tenancy
      @limit = limit
      @as_of = as_of
      @periods = periods
    end

    def call
      t = tenancy
      return [] unless t

      entity = t.accounting_entity
      return [] unless entity

      account = entity.accounts.find_by(key: "tenant_receivable")
      return [] unless account

      base_scope = account.postings
                          .joins(:journal_entry)
                          .where(tenancy_id: t.id)
      base_scope = base_scope.where("journal_entries.occurred_on <= ?", as_of) if as_of.present?

      visible_scope = periods ? base_scope.where(journal_entries: { occurred_on: periods }) : base_scope

      recent_postings = visible_scope
        .includes(
          journal_entry: [
            :source,
            :reversal,
            reversal_of: [ :source, :reversal, postings: [ :account, :property, :rentable_unit, :tenancy, :party ] ],
            postings: [ :account, :property, :rentable_unit, :tenancy, :party ]
          ]
        )
        .order("journal_entries.occurred_on DESC, journal_entries.id DESC, postings.id DESC")
        .limit(limit)
        .to_a

      return [] if recent_postings.empty?

      oldest_recent = recent_postings.last

      prior_balance_cents = base_scope
        .where(
          "journal_entries.occurred_on < :date OR (journal_entries.occurred_on = :date AND (journal_entries.id < :entry_id OR (journal_entries.id = :entry_id AND postings.id < :posting_id)))",
          date: oldest_recent.journal_entry.occurred_on,
          entry_id: oldest_recent.journal_entry_id,
          posting_id: oldest_recent.id
        )
        .sum(:amount_cents)

      running = prior_balance_cents
      balances = base_scope
        .where(
          "(journal_entries.occurred_on, journal_entries.id, postings.id) >= (?, ?, ?)",
          oldest_recent.journal_entry.occurred_on, oldest_recent.journal_entry_id, oldest_recent.id
        )
        .order("journal_entries.occurred_on ASC, journal_entries.id ASC, postings.id ASC")
        .pluck(:id, :amount_cents)
        .to_h { |posting_id, amount_cents| [ posting_id, running += amount_cents ] }

      recent_postings.map do |posting|
        entry = posting.journal_entry
        projected = ActivityProjector.project(entry, as_of: as_of)

        TenantReceivableActivityQuery::StatementRow.new(
          id: entry.id,
          occurred_on: entry.occurred_on,
          journal_entry: entry,
          kind: projected.kind,
          label: projected.label,
          description: projected.description,
          amount_cents: posting.amount_cents,
          running_balance_cents: balances.fetch(posting.id),
          party: projected.party,
          source: projected.source,
          reversal: projected.reversal,
          corrected: projected.corrected,
          lifecycle_status: projected.lifecycle_status
        )
      end
    end

    private

      attr_reader :tenancy, :limit, :as_of, :periods
  end
end
