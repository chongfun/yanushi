module Expenses
  # The entity's expenses, newest first, narrowed by property, category, dates
  # and a search on vendor, description or reference. A filter left out narrows
  # nothing.
  #
  # A split expense is listed when one of its lines matches, but only its
  # matching lines count toward the totals. A property and a category must match
  # on the same line. The totals cover every matching expense, so a caller that
  # pages the list still shows the whole amount.
  class ListQuery
    Result = Data.define(:expenses, :paid_total_cents, :voided_total_cents)

    # An expense without lines is matched, and counted, by its own columns.
    WITHOUT_LINES = "NOT EXISTS (SELECT 1 FROM expense_lines WHERE expense_lines.expense_id = expenses.id)"

    def self.call(...)
      new(...).call
    end

    def initialize(entity:, property_id: nil, expense_kind: nil, date_range: nil, search: nil)
      @entity = entity
      @property_id = property_id
      @expense_kind = expense_kind
      @date_range = date_range
      @search = search
    end

    def call
      scope = filtered_expenses

      Result.new(
        expenses: scope.order(paid_on: :desc, created_at: :desc),
        paid_total_cents: total_cents(scope.active),
        voided_total_cents: total_cents(scope.voided)
      )
    end

    private

      attr_reader :entity, :property_id, :expense_kind, :date_range, :search

      def filtered_expenses
        scope = entity.expenses

        if narrowed_by_line?
          own_columns = { property_id: property_id, expense_kind: expense_kind }.compact
          scope = scope.where(id: matching_lines.select(:expense_id))
                       .or(scope.where(WITHOUT_LINES).where(own_columns))
        end

        if (range = date_range)
          scope = scope.where(paid_on: range.from..range.through)
        end

        if (term = search)
          scope = scope.where(
            "expenses.vendor_name ILIKE :q OR expenses.description ILIKE :q OR expenses.external_reference ILIKE :q",
            q: "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
          )
        end

        scope
      end

      def total_cents(scope)
        return scope.sum(:amount_cents).to_i unless narrowed_by_line?

        matching_lines.where(expense_id: scope.select(:id)).sum(:amount_cents).to_i +
          scope.where(WITHOUT_LINES).sum(:amount_cents).to_i
      end

      def narrowed_by_line?
        property_id.present? || expense_kind.present?
      end

      def matching_lines
        ExpenseLine.where({ property_id: property_id, line_kind: expense_kind }.compact)
      end
  end
end
