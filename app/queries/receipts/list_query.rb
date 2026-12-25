module Receipts
  # The entity's receipts, newest first, narrowed by property, dates and a
  # search on payer name or reference. A filter left out narrows nothing.
  #
  # The totals cover every matching receipt, so a caller that pages the list
  # still shows the whole amount.
  class ListQuery
    Result = Data.define(:receipts, :received_total_cents, :voided_total_cents)

    def self.call(...)
      new(...).call
    end

    def initialize(entity:, property_id: nil, date_range: nil, search: nil)
      @entity = entity
      @property_id = property_id
      @date_range = date_range
      @search = search
    end

    def call
      scope = filtered_receipts

      Result.new(
        receipts: scope.order(received_on: :desc, created_at: :desc),
        received_total_cents: scope.active.sum(:amount_cents).to_i,
        voided_total_cents: scope.voided.sum(:amount_cents).to_i
      )
    end

    private

      attr_reader :entity, :property_id, :date_range, :search

      def filtered_receipts
        scope = entity.receipts

        if property_id
          scope = scope.joins(tenancy: :rentable_unit).where(rentable_units: { property_id: property_id })
        end

        if (range = date_range)
          scope = scope.where(received_on: range.from..range.through)
        end

        if (term = search)
          scope = scope.joins(:payer_party).where(
            "parties.display_name ILIKE :q OR receipts.external_reference ILIKE :q",
            q: "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
          )
        end

        scope
      end
  end
end
