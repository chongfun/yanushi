module ChargeWaivers
  # Voids a charge waiver so the amount is owed again. It dates the reversal on
  # the waiver's date, so the tenancy history reads as if the amount had not
  # been forgiven, the same way voiding a deposit transaction works.
  class VoidService
    def self.call(waiver:, reason: nil)
      new(waiver: waiver, reason: reason).call
    end

    def initialize(waiver:, reason: nil)
      @waiver = waiver
      @reason = reason
    end

    def call
      unless waiver.is_a?(ChargeWaiver) && waiver.persisted? && !waiver.destroyed?
        return failure("Forgiveness must be a persisted record", :invalid_source)
      end

      journal_entry = waiver.journal_entries.find_by(event_type: "charge_waived")
      return failure("Journal entry not found for forgiveness", :not_found) unless journal_entry

      description = reason&.strip.presence || "Void forgiveness ##{waiver.id}"
      result = nil # : (Dry::Monads::Result::Success | Dry::Monads::Result::Failure)?

      Charge.transaction do
        # Lock in the same order as ChargeWaivers::CreateService: tenancy, charge, then waiver.
        waiver.charge.tenancy&.lock!("FOR NO KEY UPDATE")
        waiver.charge.lock!
        waiver.lock!

        if waiver.voided?
          existing = journal_entry.reload.reversal
          result = if existing && existing.description.to_s.strip == description.to_s.strip
            ServiceResult.success(waiver: waiver, journal_entry: existing)
          else
            failure("This forgiveness was already voided", :already_voided)
          end
          raise ActiveRecord::Rollback
        end

        reverse_result = Accounting::ReverseEntryService.call(
          journal_entry: journal_entry,
          occurred_on: waiver.occurred_on,
          description: description
        )
        unless reverse_result.success?
          result = reverse_result
          raise ActiveRecord::Rollback
        end

        waiver.update_columns(voided_at: Time.current)
        result = ServiceResult.success(waiver: waiver, journal_entry: reverse_result.value!.data[:journal_entry])
      end

      result || failure("Failed to void forgiveness", :void_failed)
    end

    private

      attr_reader :waiver, :reason

      def failure(error, code)
        ServiceResult.failure(error: error, code: code)
      end
  end
end
