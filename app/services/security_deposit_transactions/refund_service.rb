module SecurityDepositTransactions
  class RefundService < CashMovementService
    private

      def transaction_kind
        "refunded"
      end

      def liability_delta(cents)
        -cents
      end

      def unrecorded_failure
        ServiceResult.failure(error: "Failed to record deposit refund", code: :refund_failed)
      end
  end
end
