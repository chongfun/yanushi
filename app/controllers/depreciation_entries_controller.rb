class DepreciationEntriesController < ApplicationController
  def create
    property = current_entity.properties.find(params.expect(:property_id))
    capital_asset = property.capital_assets.find(params.expect(:capital_asset_id))
    tax_year = entry_params[:tax_year].to_i

    result = DepreciationEntries::CreateService.call(
      capital_asset: capital_asset,
      entity: current_entity,
      tax_year: tax_year,
      amount: entry_params[:amount],
      occurred_on: entry_params[:occurred_on].presence,
      memo: entry_params[:memo]
    )

    if result.success?
      redirect_to property_tax_path(property, year: tax_year), notice: "#{tax_year} depreciation recorded for #{capital_asset.description}.", status: :see_other
    else
      redirect_to property_tax_path(property, year: tax_year.positive? ? tax_year : Date.current.year), alert: result.failure.error, status: :see_other
    end
  end

  def void
    entry = current_entity.depreciation_entries.includes(capital_asset: :property).find(params.expect(:id))
    property = entry.capital_asset.property
    year = entry.tax_year

    result = DepreciationEntries::VoidService.call(depreciation_entry: entry, entity: current_entity)
    if result.success?
      redirect_to property_tax_path(property, year: year), notice: "Depreciation entry voided and reversed.", status: :see_other
    else
      redirect_to property_tax_path(property, year: year), alert: result.failure.error, status: :see_other
    end
  end

  private

    def entry_params
      params.require(:depreciation_entry).permit(:tax_year, :amount, :occurred_on, :memo)
    end
end
