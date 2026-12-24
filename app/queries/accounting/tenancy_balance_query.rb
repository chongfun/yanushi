module Accounting
  class TenancyBalanceQuery
    def self.call(tenancy:, as_of: nil)
      new(tenancy: tenancy).balance_as_of(as_of || Date.current)
    end

    def self.balance_cents_as_of(tenancy:, as_of: nil)
      new(tenancy: tenancy).balance_cents_as_of(as_of || Date.current)
    end

    def self.min_balance_cents_between(tenancy:, from:, through: Date.current)
      new(tenancy: tenancy).min_balance_cents_between(from: from, through: through)
    end

    def initialize(tenancy:)
      @tenancy = tenancy
    end

    def balance_cents_as_of(as_of = Date.current)
      return 0 unless tenancy

      account = tenancy.accounting_entity&.accounts&.find_by(key: "tenant_receivable")
      return 0 unless account

      AccountBalanceQuery.call(
        account: account,
        as_of: as_of,
        tenancy: tenancy
      )
    end

    # Lowest end-of-day tenant_receivable balance across [from, through].
    # Ensures backdated forgiveness cannot create a historical tenant credit
    # on an intervening date between the forgiveness date and today.
    def min_balance_cents_between(from:, through: Date.current)
      return 0 unless tenancy

      account = tenancy.accounting_entity&.accounts&.find_by(key: "tenant_receivable")
      return 0 unless account

      running = AccountBalanceQuery.call(account: account, as_of: from, tenancy: tenancy)
      return running if from >= through

      min_cents = running
      daily_deltas = account.postings
                            .joins(:journal_entry)
                            .where(tenancy_id: tenancy.id)
                            .where("journal_entries.occurred_on > ? AND journal_entries.occurred_on <= ?", from, through)
                            .group("journal_entries.occurred_on")
                            .sum(:amount_cents) # : Hash[Date, Integer]

      daily_deltas.sort_by { |date, _| date }.each do |_date, delta_cents|
        running += delta_cents.to_i
        min_cents = running if running < min_cents
      end

      min_cents
    end

    def balance_as_of(as_of = Date.current)
      BigDecimal(balance_cents_as_of(as_of).to_s) / 100
    end

    def current_balance
      balance_as_of(Date.current)
    end

    def current_balance_cents
      balance_cents_as_of(Date.current)
    end

    private

      attr_reader :tenancy
  end
end
