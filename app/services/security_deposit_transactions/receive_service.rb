module SecurityDepositTransactions
  class ReceiveService < CashMovementService
    private

      def transaction_kind
        "received"
      end

      def liability_delta(cents)
        cents
      end

      def unrecorded_failure
        ServiceResult.failure(error: "Failed to record deposit receipt", code: :receipt_failed)
      end
  end
end
