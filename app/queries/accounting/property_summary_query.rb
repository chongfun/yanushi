module Accounting
  class PropertySummaryQuery
    NON_OPERATING_EXPENSE_KEYS = %w[expense_mortgage_interest expense_other_interest].freeze
    DEPRECIATION_EXPENSE_KEY = "expense_depreciation".freeze

    class SummaryResult < Data.define(
      :property,
      :date_range,
      :net_cash_movement_cents,
      :income_recognized_cents,
      :operating_expenses_cents,
      :interest_expenses_cents,
      :depreciation_expenses_cents,
      :net_operating_income_cents,
      :total_expenses_cents,
      :net_income_cents,
      :tenant_receivable_change_cents,
      :security_deposit_liability_change_cents,
      :tenant_receivable_cents,
      :security_deposits_held_cents,
      :expenses_by_account,
      :income_by_account
    )
      def net_cash_movement
        BigDecimal(net_cash_movement_cents.to_s) / 100
      end

      def income_recognized
        BigDecimal(income_recognized_cents.to_s) / 100
      end

      def operating_expenses
        BigDecimal(operating_expenses_cents.to_s) / 100
      end

      def interest_expenses
        BigDecimal(interest_expenses_cents.to_s) / 100
      end

      def net_operating_income
        BigDecimal(net_operating_income_cents.to_s) / 100
      end

      def total_expenses
        BigDecimal(total_expenses_cents.to_s) / 100
      end

      def net_income
        BigDecimal(net_income_cents.to_s) / 100
      end

      def tenant_receivable
        BigDecimal(tenant_receivable_cents.to_s) / 100
      end

      def security_deposits_held
        BigDecimal(security_deposits_held_cents.to_s) / 100
      end
    end

    def self.call(property:, from: nil, through: nil, year: nil, date_range: nil)
      new(
        property: property,
        from: from,
        through: through,
        year: year,
        date_range: date_range
      ).call
    end

    def initialize(property:, from: nil, through: nil, year: nil, date_range: nil)
      @property = property
      @date_range = date_range || DateRange.parse(from: from, through: through, year: year)
    end

    def call
      prop = property
      return empty_summary unless prop && date_range.valid?

      period_totals = scoped_period_postings(prop)
        .joins(:account)
        .group("accounts.account_type", "accounts.key", "accounts.account_subtype")
        .sum(:amount_cents)

      net_cash_movement_cents = 0
      income_recognized_cents = 0
      operating_expenses_cents = 0
      interest_expenses_cents = 0
      depreciation_expenses_cents = 0
      tenant_receivable_change_cents = 0
      security_deposit_liability_change_cents = 0

      expenses_by_acc = Hash.new(0) # : Hash[String, Integer]
      income_by_acc = Hash.new(0) # : Hash[String, Integer]

      period_totals.each do |group, amount|
        account_type, acc_key, account_subtype = group
        raw_cents = amount.to_i

        case account_type
        when "asset"
          if Account::CASH_SUBTYPES.include?(account_subtype)
            net_cash_movement_cents += raw_cents
          elsif acc_key == "tenant_receivable"
            tenant_receivable_change_cents += raw_cents
          end
        when "liability"
          if acc_key == "security_deposits_held"
            # Liability credit is negative raw cents, so positive liability increase is -amount_cents
            security_deposit_liability_change_cents += -raw_cents
          end
        when "expense"
          key_str = acc_key.to_s
          expenses_by_acc[key_str] = ((expenses_by_acc[key_str] || 0) + raw_cents).to_i

          if NON_OPERATING_EXPENSE_KEYS.include?(key_str)
            interest_expenses_cents += raw_cents
          elsif key_str == DEPRECIATION_EXPENSE_KEY
            depreciation_expenses_cents += raw_cents
          else
            operating_expenses_cents += raw_cents
          end
        when "income"
          amt = -raw_cents
          income_recognized_cents += amt
          key_str = acc_key.to_s
          income_by_acc[key_str] = ((income_by_acc[key_str] || 0) + amt).to_i
        end
      end

      net_operating_income_cents = income_recognized_cents - operating_expenses_cents
      total_expenses_cents = operating_expenses_cents + interest_expenses_cents + depreciation_expenses_cents
      net_income_cents = income_recognized_cents - total_expenses_cents

      point_in_time_raw = prop.accounting_postings
        .joins(:journal_entry, :account)
        .where(accounts: { entity_id: prop.entity_id, key: %w[tenant_receivable security_deposits_held] })
        .where("journal_entries.occurred_on <= ?", date_range.as_of)
        .group("accounts.key")
        .sum(:amount_cents)

      tenant_receivable_cents = point_in_time_raw.fetch("tenant_receivable", 0).to_i
      security_deposits_held_cents = -point_in_time_raw.fetch("security_deposits_held", 0).to_i

      SummaryResult.new(
        property: prop,
        date_range: date_range,
        net_cash_movement_cents: net_cash_movement_cents,
        income_recognized_cents: income_recognized_cents,
        operating_expenses_cents: operating_expenses_cents,
        interest_expenses_cents: interest_expenses_cents,
        depreciation_expenses_cents: depreciation_expenses_cents,
        net_operating_income_cents: net_operating_income_cents,
        total_expenses_cents: total_expenses_cents,
        net_income_cents: net_income_cents,
        tenant_receivable_change_cents: tenant_receivable_change_cents,
        security_deposit_liability_change_cents: security_deposit_liability_change_cents,
        tenant_receivable_cents: tenant_receivable_cents,
        security_deposits_held_cents: security_deposits_held_cents,
        expenses_by_account: expenses_by_acc,
        income_by_account: income_by_acc
      )
    end

    private

      attr_reader :property, :date_range

      def scoped_period_postings(prop)
        scope = prop.accounting_postings.joins(:journal_entry)
        if date_range.from
          scope.where("journal_entries.occurred_on BETWEEN ? AND ?", date_range.from, date_range.through)
        else
          scope.where("journal_entries.occurred_on <= ?", date_range.through)
        end
      end

      def empty_summary
        SummaryResult.new(
          property: property,
          date_range: date_range,
          net_cash_movement_cents: 0,
          income_recognized_cents: 0,
          operating_expenses_cents: 0,
          interest_expenses_cents: 0,
          depreciation_expenses_cents: 0,
          net_operating_income_cents: 0,
          total_expenses_cents: 0,
          net_income_cents: 0,
          tenant_receivable_change_cents: 0,
          security_deposit_liability_change_cents: 0,
          tenant_receivable_cents: 0,
          security_deposits_held_cents: 0,
          expenses_by_account: {},
          income_by_account: {}
        )
      end
  end
end
