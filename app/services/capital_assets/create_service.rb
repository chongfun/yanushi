module CapitalAssets
  class CreateService
    def self.call(
      property:,
      description:,
      asset_class:,
      placed_in_service_on:,
      cost: nil,
      cost_cents: nil,
      land_basis: nil,
      land_basis_cents: nil,
      recovery_years: nil,
      recovery_years_tenths: nil,
      payment_account: nil,
      payment_account_id: nil,
      rentable_unit: nil,
      vendor_name: nil,
      external_reference: nil,
      disposed_on: nil,
      entity: nil
    )
      new(
        property: property,
        description: description,
        asset_class: asset_class,
        placed_in_service_on: placed_in_service_on,
        cost: cost,
        cost_cents: cost_cents,
        land_basis: land_basis,
        land_basis_cents: land_basis_cents,
        recovery_years: recovery_years,
        recovery_years_tenths: recovery_years_tenths,
        payment_account: payment_account,
        payment_account_id: payment_account_id,
        rentable_unit: rentable_unit,
        vendor_name: vendor_name,
        external_reference: external_reference,
        disposed_on: disposed_on,
        entity: entity
      ).call
    end

    def initialize(
      property:,
      description:,
      asset_class:,
      placed_in_service_on:,
      cost: nil,
      cost_cents: nil,
      land_basis: nil,
      land_basis_cents: nil,
      recovery_years: nil,
      recovery_years_tenths: nil,
      payment_account: nil,
      payment_account_id: nil,
      rentable_unit: nil,
      vendor_name: nil,
      external_reference: nil,
      disposed_on: nil,
      entity: nil
    )
      @property = property
      @description = description.to_s.strip
      @asset_class = asset_class.to_s.strip
      @raw_placed_on = placed_in_service_on
      @raw_cost = cost
      @raw_cost_cents = cost_cents
      @raw_land_basis = land_basis
      @raw_land_basis_cents = land_basis_cents
      @raw_recovery_years = recovery_years
      @raw_recovery_tenths = recovery_years_tenths
      @payment_account = payment_account
      @payment_account_id = payment_account_id
      @rentable_unit = rentable_unit
      @vendor_name = vendor_name.to_s.strip.presence
      @external_reference = external_reference.to_s.strip.presence
      @raw_disposed_on = disposed_on
      @entity = entity
    end

    def call
      return ServiceResult.failure(error: "Property is required", code: :invalid_input) unless property
      return ServiceResult.failure(error: "Description is required", code: :invalid_input) if description.blank?

      target_entity = entity || property.entity
      return ServiceResult.failure(error: "Property does not belong to entity", code: :ownership_mismatch) if property.entity_id != target_entity.id

      placed_date = parse_date(raw_placed_on)
      return ServiceResult.failure(error: "Placed-in-service date must be valid", code: :invalid_input) unless placed_date

      disp_date = raw_disposed_on.present? ? parse_date(raw_disposed_on) : nil
      if raw_disposed_on.present? && disp_date.nil?
        return ServiceResult.failure(error: "Disposal date must be valid", code: :invalid_input)
      end

      resolved_cost = parse_cents(raw_cost_cents, raw_cost)
      return ServiceResult.failure(error: "Cost basis must be greater than zero", code: :invalid_amount) if resolved_cost.nil? || resolved_cost <= 0

      resolved_land = if raw_land_basis_cents.present? || raw_land_basis.present?
        parsed_land = parse_cents(raw_land_basis_cents, raw_land_basis, allow_zero: true)
        return ServiceResult.failure(error: "Land basis must be zero or greater", code: :invalid_amount) if parsed_land.nil? || parsed_land < 0
        parsed_land
      else
        0
      end

      if resolved_land > resolved_cost
        return ServiceResult.failure(error: "Land basis cannot exceed total cost basis", code: :invalid_amount)
      end

      resolved_tenths = parse_recovery_tenths
      return ServiceResult.failure(error: "Recovery period must be greater than zero", code: :invalid_input) if resolved_tenths.nil? || resolved_tenths <= 0

      resolved_account = if payment_account.is_a?(Account)
        payment_account
      elsif payment_account_id.present?
        acct = target_entity.accounts.find_by(id: payment_account_id)
        return ServiceResult.failure(error: "Payment account was not found", code: :validation_error) unless acct
        acct
      end

      asset = CapitalAsset.new(
        entity: target_entity,
        property: property,
        rentable_unit: rentable_unit,
        payment_account: resolved_account,
        description: description,
        asset_class: asset_class,
        placed_in_service_on: placed_date,
        disposed_on: disp_date,
        cost_cents: resolved_cost,
        land_basis_cents: resolved_land,
        depreciable_basis_cents: resolved_cost - resolved_land,
        recovery_years_tenths: resolved_tenths,
        vendor_name: vendor_name,
        external_reference: external_reference
      )

      unless asset.valid?
        return ServiceResult.failure(error: asset.errors.full_messages.to_sentence, code: :validation_error, data: { capital_asset: asset })
      end

      posted_asset = nil # : CapitalAsset?
      journal_entry = nil # : JournalEntry?
      post_failure = nil # : Dry::Monads::Result::Failure?

      CapitalAsset.transaction do
        asset.save!

        post_res = Accounting::PostEntryService.call(
          entity: target_entity,
          source: asset,
          event_type: "capital_asset_acquired",
          occurred_on: asset.placed_in_service_on,
          description: "Capital improvement: #{asset.description}",
          postings: [
            Accounting::PostingSpec.new(
              account_key: "fixed_assets",
              amount_cents: asset.cost_cents,
              property: asset.property,
              rentable_unit: asset.rentable_unit
            ),
            Accounting::PostingSpec.new(
              account: asset.payment_account,
              amount_cents: -asset.cost_cents,
              property: asset.property,
              rentable_unit: asset.rentable_unit
            )
          ]
        )

        unless post_res.success?
          post_failure = post_res
          raise ActiveRecord::Rollback
        end

        entry = post_res.value!.data[:journal_entry] # : JournalEntry
        journal_entry = entry
        asset.update_columns(posted_at: entry.posted_at)
        posted_asset = asset
      end

      return post_failure if post_failure

      if (pa = posted_asset) && pa.posted?
        ServiceResult.success({ capital_asset: pa, journal_entry: journal_entry })
      else
        ServiceResult.failure(error: "Failed to post capital asset acquisition", code: :posting_failed, data: { capital_asset: asset })
      end
    end

    private

      attr_reader :property, :description, :asset_class, :raw_placed_on, :raw_cost, :raw_cost_cents,
                  :raw_land_basis, :raw_land_basis_cents, :raw_recovery_years, :raw_recovery_tenths,
                  :payment_account, :payment_account_id, :rentable_unit, :vendor_name, :external_reference,
                  :raw_disposed_on, :entity

      def parse_recovery_tenths
        if raw_recovery_tenths.present?
          val = raw_recovery_tenths.to_i
          val.positive? ? val : nil
        elsif raw_recovery_years.present?
          str = raw_recovery_years.is_a?(Numeric) ? raw_recovery_years.to_s : raw_recovery_years.to_s.strip
          return nil unless str.match?(/\A\d+(\.\d)?\z/)
          tenths = (BigDecimal(str) * 10).round.to_i
          tenths.positive? ? tenths : nil
        else
          CapitalAsset::DEFAULT_RECOVERY_TENTHS[asset_class]
        end
      end

      def parse_date(val)
        return val if val.is_a?(Date)
        Date.parse(val.to_s)
      rescue Date::Error, ArgumentError
        nil
      end

      def parse_cents(raw_c, raw_a, allow_zero: false)
        if raw_c.present?
          return nil unless raw_c.is_a?(Integer)
          return nil if allow_zero ? raw_c < 0 : raw_c <= 0
          raw_c
        elsif raw_a.present?
          str = raw_a.is_a?(Numeric) ? raw_a.to_s : raw_a.to_s.strip
          return nil unless str.match?(/\A\d+(\.\d{1,2})?\z/)
          dec = BigDecimal(str)
          return nil if allow_zero ? dec < 0 : dec <= 0
          (dec * 100).round
        end
      rescue ArgumentError
        nil
      end
  end
end
