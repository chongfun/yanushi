module CapitalAssets
  class CorrectService
    def self.call(
      capital_asset:,
      entity: nil,
      description: nil,
      asset_class: nil,
      placed_in_service_on: nil,
      disposed_on: :not_set,
      cost: nil,
      cost_cents: nil,
      land_basis: nil,
      land_basis_cents: nil,
      recovery_years: nil,
      payment_account: :not_set,
      payment_account_id: :not_set,
      rentable_unit: :not_set,
      vendor_name: :not_set,
      external_reference: :not_set
    )
      new(
        capital_asset: capital_asset,
        entity: entity,
        description: description,
        asset_class: asset_class,
        placed_in_service_on: placed_in_service_on,
        disposed_on: disposed_on,
        cost: cost,
        cost_cents: cost_cents,
        land_basis: land_basis,
        land_basis_cents: land_basis_cents,
        recovery_years: recovery_years,
        payment_account: payment_account,
        payment_account_id: payment_account_id,
        rentable_unit: rentable_unit,
        vendor_name: vendor_name,
        external_reference: external_reference
      ).call
    end

    def initialize(
      capital_asset:,
      entity: nil,
      description: nil,
      asset_class: nil,
      placed_in_service_on: nil,
      disposed_on: :not_set,
      cost: nil,
      cost_cents: nil,
      land_basis: nil,
      land_basis_cents: nil,
      recovery_years: nil,
      payment_account: :not_set,
      payment_account_id: :not_set,
      rentable_unit: :not_set,
      vendor_name: :not_set,
      external_reference: :not_set
    )
      @capital_asset = capital_asset
      @entity = entity
      @description = description.presence || capital_asset&.description
      @asset_class = asset_class.presence || capital_asset&.asset_class
      @placed_in_service_on = placed_in_service_on.presence || capital_asset&.placed_in_service_on
      @disposed_on = disposed_on
      @cost = cost
      @cost_cents = cost_cents
      @land_basis = land_basis
      @land_basis_cents = land_basis_cents
      @recovery_years = recovery_years
      @payment_account = payment_account
      @payment_account_id = payment_account_id
      @rentable_unit = rentable_unit
      @vendor_name = vendor_name
      @external_reference = external_reference
    end

    def call
      return ServiceResult.failure(error: "Capital asset is required", code: :invalid_input) unless capital_asset.is_a?(CapitalAsset) && capital_asset.persisted?
      return ServiceResult.failure(error: "Capital asset was not found", code: :not_found) if entity && capital_asset.accounting_entity != entity

      target_entity = entity || capital_asset.entity
      failure_result = nil # : Dry::Monads::Result::Failure?
      replacement = nil # : CapitalAsset?
      journal_entry = nil # : JournalEntry?

      capital_asset.with_lock do
        return ServiceResult.failure(error: "Capital asset has already been voided", code: :already_voided) if capital_asset.voided?

        if capital_asset.depreciation_entries.active.exists?
          return ServiceResult.failure(
            error: "Void all active depreciation entries on this asset before correcting the capital asset.",
            code: :active_depreciation
          )
        end

        void_res = CapitalAssets::VoidService.call(capital_asset: capital_asset, entity: target_entity, reason: "Corrected capital asset ##{capital_asset.id}")
        unless void_res.success?
          failure_result = void_res
          raise ActiveRecord::Rollback
        end

        use_original_cost = cost.nil? && cost_cents.nil?
        use_original_land = land_basis.nil? && land_basis_cents.nil?
        resolved_payment_account = if payment_account != :not_set
          payment_account
        elsif payment_account_id == :not_set
          capital_asset.payment_account
        end
        resolved_payment_account_id = payment_account_id == :not_set ? nil : payment_account_id

        create_res = CapitalAssets::CreateService.call(
          entity: target_entity,
          property: capital_asset.property,
          description: description,
          asset_class: asset_class,
          placed_in_service_on: placed_in_service_on,
          disposed_on: disposed_on == :not_set ? capital_asset.disposed_on : disposed_on,
          cost: cost,
          cost_cents: use_original_cost ? capital_asset.cost_cents : cost_cents,
          land_basis: land_basis,
          land_basis_cents: use_original_land ? capital_asset.land_basis_cents : land_basis_cents,
          recovery_years: recovery_years,
          recovery_years_tenths: recovery_years.present? ? nil : capital_asset.recovery_years_tenths,
          payment_account: resolved_payment_account,
          payment_account_id: resolved_payment_account_id,
          rentable_unit: rentable_unit == :not_set ? capital_asset.rentable_unit : rentable_unit,
          vendor_name: vendor_name == :not_set ? capital_asset.vendor_name : vendor_name,
          external_reference: external_reference == :not_set ? capital_asset.external_reference : external_reference
        )

        unless create_res.success?
          failure_result = create_res
          raise ActiveRecord::Rollback
        end

        created_rep = create_res.value!.data[:capital_asset]
        unless created_rep
          failure_result = ServiceResult.failure(error: "Failed to create replacement capital asset", code: :correction_failed)
          raise ActiveRecord::Rollback
        end

        replacement = created_rep
        journal_entry = create_res.value!.data[:journal_entry]
        capital_asset.update_columns(superseded_by_id: created_rep.id)
      end

      return failure_result if failure_result

      if replacement
        ServiceResult.success({ original: capital_asset, replacement: replacement, capital_asset: replacement, journal_entry: journal_entry })
      else
        ServiceResult.failure(error: "Failed to correct capital asset", code: :correction_failed)
      end
    end

    private

      attr_reader :capital_asset, :entity, :description, :asset_class, :placed_in_service_on, :disposed_on,
                  :cost, :cost_cents, :land_basis, :land_basis_cents, :recovery_years,
                  :payment_account, :payment_account_id, :rentable_unit, :vendor_name, :external_reference
  end
end
