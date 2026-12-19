module Accounting
  class PostingSpec
    attr_reader :account_key, :account, :account_id, :amount_cents, :property, :rentable_unit, :tenancy, :party, :memo

    def initialize(amount_cents:, account_key: nil, account: nil, account_id: nil, property: nil, rentable_unit: nil, tenancy: nil, party: nil, memo: nil)
      @account_key = account_key&.to_s
      @account = account
      @account_id = account_id
      @amount_cents = amount_cents
      @property = property
      @rentable_unit = rentable_unit
      @tenancy = tenancy
      @party = party
      @memo = memo
    end
  end
end
