module Dashboards
  class RecentActivityQuery
    def self.call(entity:, through: Date.current, limit: 8)
      new(entity: entity, through: through, limit: limit).call
    end

    def initialize(entity:, through: Date.current, limit: 8)
      @entity = entity
      @through = DateParser.parse(through) || Date.current
      @limit = limit
    end

    def call
      e = entity
      return [] unless e

      entries = e.journal_entries
                 .where("occurred_on <= ?", through)
                 .order(occurred_on: :desc, id: :desc)
                 .limit(limit)
                 .includes(
                   :source,
                   :reversal,
                   postings: [ :account, :property, :rentable_unit, :tenancy, :party ],
                   reversal_of: [
                     :source,
                     :reversal,
                     postings: [ :account, :property, :rentable_unit, :tenancy, :party ]
                   ]
                 )

      entries.map do |entry|
        Accounting::ActivityProjector.project(entry, as_of: through)
      end
    end

    private

      attr_reader :entity, :through, :limit
  end
end
