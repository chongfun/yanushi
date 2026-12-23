module Accounting
  class NaturalBalance
    DEBIT_TYPES = %w[asset expense].freeze

    def self.multiplier_for(account_or_type)
      type = resolve_type(account_or_type)
      DEBIT_TYPES.include?(type) ? 1 : -1
    end

    def self.convert(account_or_type, raw_balance_cents)
      return 0 if raw_balance_cents.nil?

      raw_balance_cents * multiplier_for(account_or_type)
    end

    private

      def self.resolve_type(account_or_type)
        if account_or_type.respond_to?(:account_type)
          account_or_type.account_type.to_s
        else
          account_or_type.to_s
        end
      end
  end
end
