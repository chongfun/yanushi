module Transfers
  class VoidService
    def self.call(transfer:, reason: nil)
      new(transfer: transfer, reason: reason).call
    end

    def initialize(transfer:, reason: nil)
      @transfer = transfer
      @reason = reason.to_s.strip.presence
    end

    def call
      unless transfer.is_a?(Transfer) && transfer.persisted? && !transfer.destroyed?
        return ServiceResult.failure(error: "Transfer must be a persisted Transfer record", code: :invalid_source)
      end

      journal_entry = transfer.journal_entries.find_by(event_type: "transfer_posted")
      unless journal_entry
        return ServiceResult.failure(error: "Journal entry not found for transfer", code: :not_found)
      end

      reversal_entry = nil # : JournalEntry?
      failure_result = nil # : Dry::Monads::Result::Failure?

      transfer.with_lock do
        if transfer.superseded?
          failure_result = ServiceResult.failure(error: "Cannot void a superseded transfer", code: :already_superseded)
          raise ActiveRecord::Rollback
        end

        if transfer.voided?
          failure_result = ServiceResult.failure(error: "Transfer has already been voided", code: :already_voided)
          raise ActiveRecord::Rollback
        end

        desc = reason || "Void transfer ##{transfer.id}"
        rev_res = Accounting::ReverseEntryService.call(
          journal_entry: journal_entry,
          occurred_on: transfer.occurred_on,
          description: desc
        )

        unless rev_res.success?
          failure_result = rev_res
          raise ActiveRecord::Rollback
        end

        reversal_entry = rev_res.value!.data[:journal_entry]
        transfer.update_columns(voided_at: Time.current)
      end

      if (f = failure_result)
        f
      elsif reversal_entry
        ServiceResult.success(transfer: transfer, journal_entry: reversal_entry)
      else
        ServiceResult.failure(error: "Failed to void transfer", code: :void_failed)
      end
    end

    private

      attr_reader :transfer, :reason
  end
end
