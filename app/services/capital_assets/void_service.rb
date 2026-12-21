module CapitalAssets
  class VoidService
    def self.call(capital_asset:, entity: nil, reason: nil)
      new(capital_asset: capital_asset, entity: entity, reason: reason).call
    end

    def initialize(capital_asset:, entity: nil, reason: nil)
      @capital_asset = capital_asset
      @entity = entity
      @reason = reason.to_s.strip.presence
    end

    def call
      return ServiceResult.failure(error: "Capital asset is required", code: :invalid_input) unless capital_asset.is_a?(CapitalAsset) && capital_asset.persisted?
      return ServiceResult.failure(error: "Capital asset was not found", code: :not_found) if entity && capital_asset.accounting_entity != entity

      failure_result = nil # : Dry::Monads::Result::Failure?

      capital_asset.with_lock do
        return ServiceResult.success(capital_asset) if capital_asset.voided?

        if capital_asset.depreciation_entries.active.exists?
          return ServiceResult.failure(
            error: "Void all active depreciation entries on this asset before voiding the capital asset.",
            code: :active_depreciation
          )
        end

        entry = capital_asset.journal_entries.find_by(event_type: "capital_asset_acquired")
        if entry
          rev_res = Accounting::ReverseEntryService.call(
            journal_entry: entry,
            occurred_on: capital_asset.placed_in_service_on,
            description: reason || "Void capital asset ##{capital_asset.id}"
          )
          unless rev_res.success?
            failure_result = rev_res
            raise ActiveRecord::Rollback
          end
        end

        capital_asset.update_columns(voided_at: Time.current)
      end

      return failure_result if failure_result

      ServiceResult.success(capital_asset)
    end

    private

      attr_reader :capital_asset, :entity, :reason
  end
end
