module Tenancies
  # Sorts a statement's rows into what was charged and what was paid or
  # credited, so the document can total each and still add up to the closing
  # balance. A reversal counts against the kind of entry it undoes.
  class StatementSummary
    PAYMENT_EVENTS = %w[receipt_posted charge_waived deposit_applied].freeze

    attr_reader :rows, :opening_cents, :closing_cents

    def initialize(result)
      @rows = result.rows
      @opening_cents = result.opening_balance_cents
      @closing_cents = result.closing_balance_cents
    end

    def payment?(row)
      PAYMENT_EVENTS.include?(origin_event(row))
    end

    # Returns a payment only, and not a credit or the reversal of either.
    def payment_received?(row)
      !row.reversal && origin_event(row) == "receipt_posted"
    end

    def payment_reversal?(row)
      row.reversal && origin_event(row) == "receipt_posted"
    end

    def charges_cents
      rows.reject { |row| payment?(row) }.sum(&:amount_cents)
    end

    # Counts what came off the balance as a positive number.
    def payments_cents
      -rows.select { |row| payment?(row) }.sum(&:amount_cents)
    end

    # Returns the balance change from entries the rows leave out. The tenant
    # portal hides the dates between a tenant's stays, and the balances still
    # count them.
    def unlisted_cents
      closing_cents - opening_cents - rows.sum(&:amount_cents)
    end

    def corrections?
      rows.any? { |row| row.reversal || !row.active? }
    end

    private

      # Returns the kind of entry a row records, or the kind a reversal undoes.
      def origin_event(row)
        entry = row.journal_entry
        (entry.reversal_of || entry).event_type
      end
  end
end
