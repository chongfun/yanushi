module Receipts
  class CorrectForm < BaseForm
    validate :tenancy_is_chosen
    validate :payer_is_chosen
    validate :payment_account_is_known
    validate :replacement_is_valid

    # Starts from the original receipt, so a field the request leaves out keeps
    # its value.
    def initialize(receipt:, params: nil)
      super(entity: receipt.entity)
      @original = receipt
      assign_attributes(
        tenancy_id: receipt.tenancy_id,
        payer_party_id: receipt.payer_party_id,
        payment_account_id: receipt.payment_account_id,
        amount: receipt.formatted_amount,
        received_on: receipt.received_on,
        payment_method: receipt.payment_method,
        external_reference: receipt.external_reference,
        memo: receipt.memo
      )
      assign_attributes(params) if params
    end

    # Returns the replacement receipt, or nil with the reasons in `errors`.
    def save
      return unless valid?

      result = CorrectService.call(
        receipt: original,
        tenancy: tenancy,
        payer_party: payer_party,
        payment_account_id: payment_account_id,
        amount: amount,
        received_on: received_on,
        payment_method: payment_method,
        external_reference: external_reference,
        memo: memo
      )

      if result.success?
        result.value!.data[:receipt]
      else
        failure = result.failure
        add_failure(failure, record: failure.data && failure.data[:receipt])
      end
    end

    private

      attr_reader :original

      # The service keeps the original's tenancy and payer when it gets none, so
      # clearing one has to be caught here.
      def tenancy_is_chosen
        errors.add(:tenancy_id, tenancy_id ? "Tenancy was not found" : "must be selected") if tenancy.nil?
      end

      def payer_is_chosen
        errors.add(:payer_party_id, payer_party_id ? "Payer was not found" : "must be selected") if payer_party.nil?
      end

      def payment_account_is_known
        errors.add(:payment_account_id, "Payment account was not found") if payment_account_id && payment_account.nil?
      end

      # Asks the model about every field at once. The service stops at the first
      # one it can't use.
      def replacement_is_valid
        replacement = Receipt.new(
          entity: entity,
          tenancy: tenancy,
          payer_party: payer_party,
          payment_account: payment_account,
          amount: amount,
          received_on: received_on,
          payment_method: payment_method,
          external_reference: external_reference,
          memo: memo
        )
        replacement.validate

        # The checks above have already reported these.
        replacement.errors.delete(:tenancy) if tenancy.nil?
        replacement.errors.delete(:payer_party) if payer_party.nil?
        replacement.errors.delete(:payment_account) if payment_account_id && payment_account.nil?

        # The model says "is not a number" about a blank amount.
        if amount.blank?
          replacement.errors.delete(:amount_cents)
          errors.add(:amount, :blank)
        end

        # Correcting voids the original, which frees its reference for the replacement.
        if replacement.external_reference == original.external_reference &&
           replacement.payment_method == original.payment_method
          replacement.errors.delete(:external_reference)
        end

        errors.merge!(replacement.errors)
      end
  end
end
