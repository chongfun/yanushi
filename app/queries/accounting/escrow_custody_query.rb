module Accounting
  class EscrowCustodyQuery
    class EscrowCustodyResult < Data.define(
      :escrow_accounts,
      :escrow_balance_cents,
      :security_deposits_held_cents,
      :difference_cents,
      :has_escrow_accounts,
      :funded
    )
      def has_escrow_accounts?
        has_escrow_accounts
      end

      def funded?
        funded
      end
    end

    def self.call(entity:, as_of: Date.current)
      new(entity: entity, as_of: as_of).call
    end

    def initialize(entity:, as_of: Date.current)
      @entity = entity
      @as_of = as_of
    end

    def call
      escrow_accts = entity.accounts.escrow_accounts.order(:name, :id).to_a
      deposits_liability_acct = entity.accounts.find_by(key: "security_deposits_held")

      account_ids = escrow_accts.map(&:id)
      account_ids << deposits_liability_acct.id if deposits_liability_acct

      if account_ids.empty?
        return EscrowCustodyResult.new(
          escrow_accounts: escrow_accts,
          escrow_balance_cents: 0,
          security_deposits_held_cents: 0,
          difference_cents: 0,
          has_escrow_accounts: false,
          funded: true
        )
      end

      raw_sums = Posting.joins(:journal_entry)
                        .where(account_id: account_ids)
                        .where("journal_entries.occurred_on <= ?", as_of)
                        .group(:account_id)
                        .sum(:amount_cents)

      escrow_balance_cents = escrow_accts.sum do |acc|
        Accounting::NaturalBalance.convert(acc, raw_sums[acc.id] || 0)
      end

      liability_cents = if deposits_liability_acct
        Accounting::NaturalBalance.convert(deposits_liability_acct, raw_sums[deposits_liability_acct.id] || 0)
      else
        0
      end

      difference_cents = escrow_balance_cents - liability_cents

      EscrowCustodyResult.new(
        escrow_accounts: escrow_accts,
        escrow_balance_cents: escrow_balance_cents,
        security_deposits_held_cents: liability_cents,
        difference_cents: difference_cents,
        has_escrow_accounts: escrow_accts.any?,
        funded: difference_cents >= 0
      )
    end

    private

      attr_reader :entity, :as_of
  end
end
