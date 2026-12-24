module SecurityDepositTransactions
  # Posts the journal entry for a deposit transaction of any kind. New and
  # replacement transactions both go through here so their entries match.
  class PostService
    def self.call(transaction:)
      new(transaction: transaction).call
    end

    def initialize(transaction:)
      @transaction = transaction
    end

    def call
      kind = transaction.transaction_kind
      cents = transaction.amount_cents

      case kind
      when "received"
        postings = [ cash_posting(cents), held_posting(-cents) ]
        description = "Security deposit received"
      when "refunded"
        postings = [ held_posting(cents), cash_posting(-cents) ]
        description = "Security deposit refund"
      when "applied"
        postings = [ held_posting(cents), receivable_posting(-cents) ]
        description = "Security deposit applied to #{charge_description}"
      else
        return ServiceResult.failure(error: "Unknown transaction kind", code: :invalid_input)
      end

      Accounting::PostEntryService.call(
        source: transaction,
        event_type: "deposit_#{kind}",
        occurred_on: transaction.occurred_on,
        postings: postings,
        description: transaction.memo.presence || description
      )
    end

    private

      attr_reader :transaction

      def cash_posting(amount_cents)
        Accounting::PostingSpec.new(
          account: transaction.payment_account,
          amount_cents: amount_cents,
          tenancy: transaction.tenancy,
          party: transaction.party
        )
      end

      # An applied transaction has no party.
      def held_posting(amount_cents)
        Accounting::PostingSpec.new(
          account_key: "security_deposits_held",
          amount_cents: amount_cents,
          tenancy: transaction.tenancy,
          party: transaction.party
        )
      end

      def receivable_posting(amount_cents)
        Accounting::PostingSpec.new(
          account_key: "tenant_receivable",
          amount_cents: amount_cents,
          tenancy: transaction.tenancy
        )
      end

      def charge_description
        charge = transaction.charge
        return "charge" unless charge

        charge.description || charge.charge_kind.titleize
      end
  end
end
