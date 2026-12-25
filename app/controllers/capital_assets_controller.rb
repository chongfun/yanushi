class CapitalAssetsController < ApplicationController
  before_action :set_property
  before_action :set_capital_asset, only: %i[show correction correct void]
  before_action :set_form_data, only: %i[new create correction correct]

  def show
    @depreciation_entries = @capital_asset.depreciation_entries.order(tax_year: :desc, id: :desc)
    @journal_entries = @capital_asset.journal_entries.includes(postings: :account).order(:occurred_on, :id)
  end

  def new
    @capital_asset = @property.capital_assets.new(
      entity: current_entity,
      asset_class: "appliance_equipment",
      placed_in_service_on: Date.current,
      payment_account: current_entity.default_operating_account
    )
  end

  def create
    unit = unit_from_params
    result = CapitalAssets::CreateService.call(
      entity: current_entity,
      property: @property,
      rentable_unit: unit,
      payment_account_id: capital_asset_params[:payment_account_id],
      description: capital_asset_params[:description],
      asset_class: capital_asset_params[:asset_class],
      placed_in_service_on: capital_asset_params[:placed_in_service_on],
      disposed_on: capital_asset_params[:disposed_on],
      cost: capital_asset_params[:cost],
      land_basis: capital_asset_params[:land_basis],
      recovery_years: capital_asset_params[:recovery_years],
      vendor_name: capital_asset_params[:vendor_name],
      external_reference: capital_asset_params[:external_reference]
    )

    if result.success?
      asset = result.value!.data[:capital_asset]
      redirect_to property_capital_asset_path(@property, asset), notice: "Capital asset recorded and posted.", status: :see_other
    else
      failure = result.failure
      @capital_asset = failure.data&.fetch(:capital_asset, nil) || @property.capital_assets.new(
        description: capital_asset_params[:description],
        asset_class: capital_asset_params[:asset_class],
        placed_in_service_on: capital_asset_params[:placed_in_service_on],
        vendor_name: capital_asset_params[:vendor_name],
        external_reference: capital_asset_params[:external_reference],
        payment_account_id: capital_asset_params[:payment_account_id],
        rentable_unit: unit,
        entity: current_entity
      )
      @typed_params = capital_asset_params
      # An asset that failed its own validations already has an error on each field.
      @capital_asset.errors.add(failure.field || :base, failure.error) if @capital_asset.errors.empty?
      render :new, status: :unprocessable_content
    end
  end

  def correction
    if @capital_asset.voided? || @capital_asset.superseded?
      return redirect_to property_capital_asset_path(@property, @capital_asset), alert: "This capital asset cannot be corrected."
    end

    @replacement_asset = @capital_asset.dup
  end

  def correct
    if @capital_asset.voided? || @capital_asset.superseded?
      return redirect_to property_capital_asset_path(@property, @capital_asset), alert: "This capital asset cannot be corrected."
    end

    unit = unit_from_params
    result = CapitalAssets::CorrectService.call(
      capital_asset: @capital_asset,
      entity: current_entity,
      rentable_unit: capital_asset_params.key?(:rentable_unit_id) ? unit : :not_set,
      payment_account_id: capital_asset_params.key?(:payment_account_id) ? capital_asset_params[:payment_account_id] : :not_set,
      description: capital_asset_params[:description],
      asset_class: capital_asset_params[:asset_class],
      placed_in_service_on: capital_asset_params[:placed_in_service_on],
      disposed_on: capital_asset_params.key?(:disposed_on) ? capital_asset_params[:disposed_on] : :not_set,
      cost: capital_asset_params[:cost],
      land_basis: capital_asset_params[:land_basis],
      recovery_years: capital_asset_params[:recovery_years],
      vendor_name: capital_asset_params.key?(:vendor_name) ? capital_asset_params[:vendor_name] : :not_set,
      external_reference: capital_asset_params.key?(:external_reference) ? capital_asset_params[:external_reference] : :not_set
    )

    if result.success?
      replacement = result.value!.data[:replacement]
      redirect_to property_capital_asset_path(@property, replacement), notice: "Capital asset corrected.", status: :see_other
    else
      failure = result.failure
      @typed_params = capital_asset_params
      @replacement_asset = @capital_asset.dup
      @replacement_asset.assign_attributes(@typed_params.except(:cost, :land_basis, :recovery_years))
      @replacement_asset.errors.add(failure.field || :base, failure.error)
      render :correction, status: :unprocessable_content
    end
  end

  def void
    result = CapitalAssets::VoidService.call(capital_asset: @capital_asset, entity: current_entity)
    if result.success?
      redirect_to property_tax_path(@property, year: @capital_asset.placed_in_service_on.year), notice: "Capital asset voided and reversed.", status: :see_other
    else
      redirect_to property_capital_asset_path(@property, @capital_asset), alert: result.failure.error, status: :see_other
    end
  end

  private

    def set_property
      @property = current_entity.properties.find(params.expect(:property_id))
    end

    def set_capital_asset
      @capital_asset = @property.capital_assets.find(params.expect(:id))
    end

    def set_form_data
      @rentable_units = @property.rentable_units.order(:name)
      @payment_accounts = Account.for_correction_select(
        current_entity.accounts.payment_sources_for_expenses,
        @capital_asset&.payment_account
      )
    end

    def unit_from_params
      uid = capital_asset_params[:rentable_unit_id].presence
      uid ? @property.rentable_units.find_by(id: uid) : nil
    end

    def capital_asset_params
      params.require(:capital_asset).permit(
        :rentable_unit_id, :payment_account_id, :description, :asset_class,
        :placed_in_service_on, :disposed_on, :cost, :land_basis, :recovery_years,
        :vendor_name, :external_reference
      )
    end
end
