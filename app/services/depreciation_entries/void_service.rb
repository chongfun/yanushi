module DepreciationEntries
  class VoidService
    def self.call(depreciation_entry:, entity: nil, reason: nil)
      new(depreciation_entry: depreciation_entry, entity: entity, reason: reason).call
    end

    def initialize(depreciation_entry:, entity: nil, reason: nil)
      @depreciation_entry = depreciation_entry
      @entity = entity
      @reason = reason.to_s.strip.presence
    end

    def call
      return ServiceResult.failure(error: "Depreciation entry is required", code: :invalid_input) unless depreciation_entry.is_a?(DepreciationEntry) && depreciation_entry.persisted?
      return ServiceResult.failure(error: "Depreciation entry was not found", code: :not_found) if entity && depreciation_entry.accounting_entity != entity

      failure_result = nil # : Dry::Monads::Result::Failure?

      depreciation_entry.with_lock do
        return ServiceResult.success(depreciation_entry) if depreciation_entry.voided?

        entry = depreciation_entry.journal_entries.find_by(event_type: "depreciation_posted")
        if entry
          rev_res = Accounting::ReverseEntryService.call(
            journal_entry: entry,
            occurred_on: depreciation_entry.occurred_on,
            description: reason || "Void #{depreciation_entry.tax_year} depreciation entry ##{depreciation_entry.id}"
          )
          unless rev_res.success?
            failure_result = rev_res
            raise ActiveRecord::Rollback
          end
        end

        depreciation_entry.update_columns(voided_at: Time.current)
      end

      return failure_result if failure_result

      ServiceResult.success(depreciation_entry)
    end

    private

      attr_reader :depreciation_entry, :entity, :reason
  end
end
