require "rails_helper"

RSpec.describe CapitalAsset, type: :model do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:other_property) { create(:property, entity: entity) }
  let(:other_unit) { create(:rentable_unit, property: other_property) }
  let(:foreign_entity) { create(:entity) }
  let(:foreign_property) { create(:property, entity: foreign_entity) }
  let(:operating) { entity.default_operating_account }

  it "validates basis math, disposal order, entity/unit ownership, payment account, and helpers" do
    asset = CapitalAsset.new(
      property: property,
      rentable_unit: unit,
      description: "  Standing Seam Roof  ",
      asset_class: "residential_building",
      placed_in_service_on: Date.new(2025, 4, 15),
      cost_cents: 2_750_000,
      land_basis_cents: 0
    )
    expect(asset).to be_valid
    expect(asset.description).to eq("Standing Seam Roof")
    expect(asset.recovery_years_tenths).to eq(275)
    expect(asset.recovery_years_display).to eq("27.5")
    expect(asset.asset_class_label).to eq("Residential building (27.5 yr)")
    expect(asset.accounting_entity).to eq(entity)

    # First-year mid-month estimate: (27500 / 27.5) * 8.5 / 12 = 708.33
    expect(asset.estimated_annual_depreciation_cents(2025)).to eq(70_833)
    expect(asset.estimated_annual_depreciation_cents(2026)).to eq(100_000)
    expect(asset.estimated_annual_depreciation_cents(2024)).to eq(0)

    asset.disposed_on = Date.new(2027, 7, 1)
    expect(asset.estimated_annual_depreciation_cents(2027)).to eq(54_167)
    expect(asset.estimated_annual_depreciation_cents(2028)).to eq(0)

    # Placed in service and disposed of in the same tax year
    short_lived = CapitalAsset.new(
      property: property,
      description: "Temporary Equipment",
      asset_class: "other",
      placed_in_service_on: Date.new(2025, 1, 10),
      disposed_on: Date.new(2025, 2, 20),
      cost_cents: 1_200_000,
      land_basis_cents: 0,
      depreciable_basis_cents: 1_200_000,
      recovery_years_tenths: 100
    )
    expect(short_lived.estimated_annual_depreciation_cents(2025)).to eq(10_000)
    expect(short_lived.estimated_annual_depreciation_cents(2026)).to eq(0)

    short_lived.placed_in_service_on = Date.new(2025, 3, 1)
    short_lived.disposed_on = Date.new(2025, 3, 20)
    expect(short_lived.estimated_annual_depreciation_cents(2025)).to eq(0)

    short_lived.placed_in_service_on = Date.new(2025, 1, 15)
    short_lived.disposed_on = Date.new(2025, 12, 20)
    expect(short_lived.estimated_annual_depreciation_cents(2025)).to eq(110_000)

    asset.disposed_on = Date.new(2024, 1, 1)
    expect(asset).not_to be_valid
    expect(asset.errors[:disposed_on]).to include("cannot be before placed-in-service date")

    bad_basis = CapitalAsset.new(
      entity: entity, property: property, description: "Bad basis", asset_class: "other",
      placed_in_service_on: Date.current, cost_cents: 100_000, land_basis_cents: 60_000, depreciable_basis_cents: 60_000
    )
    expect(bad_basis).not_to be_valid
    expect(bad_basis.errors[:depreciable_basis_cents]).to be_present

    wrong_unit = CapitalAsset.new(
      entity: entity, property: property, rentable_unit: other_unit, description: "Wrong unit",
      asset_class: "appliance_equipment", placed_in_service_on: Date.current, cost_cents: 50_000
    )
    expect(wrong_unit).not_to be_valid
    expect(wrong_unit.errors[:rentable_unit]).to include("must belong to the selected property")

    wrong_prop = CapitalAsset.new(
      entity: entity, property: foreign_property, description: "Wrong prop",
      asset_class: "appliance_equipment", placed_in_service_on: Date.current, cost_cents: 50_000
    )
    expect(wrong_prop).not_to be_valid
    expect(wrong_prop.errors[:property]).to include("must belong to the same entity")

    foreign_acct = create(:account, :operating_cash, entity: foreign_entity)
    wrong_acct = CapitalAsset.new(
      entity: entity, property: property, payment_account: foreign_acct, description: "Wrong acct",
      asset_class: "appliance_equipment", placed_in_service_on: Date.current, cost_cents: 50_000
    )
    expect(wrong_acct).not_to be_valid
    expect(wrong_acct.errors[:payment_account]).to include("must belong to the asset entity")

    sys_acct = entity.accounts.find_by!(key: "expense_repairs")
    bad_pay = CapitalAsset.new(
      entity: entity, property: property, payment_account: sys_acct, description: "Sys acct",
      asset_class: "appliance_equipment", placed_in_service_on: Date.current, cost_cents: 50_000
    )
    expect(bad_pay).not_to be_valid

    inactive_acct = create(:account, :operating_cash, entity: entity, active: false)
    inact_pay = CapitalAsset.new(
      entity: entity, property: property, payment_account: inactive_acct, description: "Inactive",
      asset_class: "appliance_equipment", placed_in_service_on: Date.current, cost_cents: 50_000
    )
    expect(inact_pay).not_to be_valid
  end

  it "prevents modifying attributes or hard deleting once posted" do
    res = CapitalAssets::CreateService.call(
      property: property, description: "HVAC System", asset_class: "appliance_equipment",
      placed_in_service_on: Date.new(2025, 1, 15), cost: "5000.00"
    )
    expect(res).to be_success
    asset = res.value!.data[:capital_asset]

    expect(asset.posted?).to be(true)
    expect(asset.active?).to be(true)
    expect(asset.voided?).to be(false)
    expect(asset.superseded?).to be(false)
    expect(asset.recovery_years_display).to eq("5")

    asset.update(description: "Changed", voided_at: Time.current, posted_at: Time.current, superseded_by_id: asset.id)
    expect(asset.errors[:description]).to be_present
    expect(asset.errors[:voided_at]).to be_present
    expect(asset.errors[:posted_at]).to be_present
    expect(asset.errors[:superseded_by_id]).to be_present

    asset.reload
    expect(asset.update(description: "Only description")).to be(false)
    expect(asset.errors[:description]).to be_present
    expect(asset.errors[:voided_at]).to be_empty

    foreign_entity = create(:entity)
    foreign_prop = create(:property, entity: foreign_entity)
    foreign_asset = CapitalAssets::CreateService.call(
      property: foreign_prop, description: "Other HVAC", asset_class: "appliance_equipment",
      placed_in_service_on: Date.new(2025, 1, 15), cost: "1000.00"
    ).value!.data[:capital_asset]
    asset.reload
    asset.superseded_by = foreign_asset
    expect(asset).not_to be_valid
    expect(asset.errors[:superseded_by]).to include("must belong to the same entity")

    expect { asset.destroy }.not_to change(CapitalAsset, :count)
    expect(asset.errors[:base]).to include("Cannot delete a posted capital asset. Void it instead.")
  end

  it "handles zero depreciable basis, blank records, and unposted mutations/destruction" do
    blank = CapitalAsset.new
    expect(blank).not_to be_valid
    expect(blank.accounting_entity).to be_nil
    expect(blank.estimated_annual_depreciation_cents(2025)).to eq(0)

    land_only = CapitalAsset.create!(
      property: property,
      description: "Lot Purchase",
      asset_class: "other",
      placed_in_service_on: Date.new(2025, 1, 1),
      cost_cents: 500_000,
      land_basis_cents: 500_000
    )
    expect(land_only.depreciable_basis_cents).to eq(0)
    expect(land_only.estimated_annual_depreciation_cents(2025)).to eq(0)

    land_only.update!(description: "Draft Lot Purchase")
    expect(land_only.reload.description).to eq("Draft Lot Purchase")
    expect { land_only.destroy! }.to change(CapitalAsset, :count).by(-1)
  end

  it "leaves voided entries out of accumulated depreciation, loaded or not" do
    asset = CapitalAssets::CreateService.call(
      property: property, description: "Water heater", asset_class: "appliance_equipment",
      placed_in_service_on: Date.new(2024, 1, 10), cost: "1000.00"
    ).value!.data[:capital_asset]
    voided, _active = [ 2024, 2025 ].map do |year|
      DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: year, amount_cents: 20_000).value!.data[:depreciation_entry]
    end
    expect(DepreciationEntries::VoidService.call(depreciation_entry: voided)).to be_success

    unloaded = CapitalAsset.find(asset.id)
    loaded = CapitalAsset.includes(:depreciation_entries).find(asset.id)

    expect(loaded.depreciation_entries).to be_loaded
    expect([ unloaded, loaded ].map(&:accumulated_depreciation_cents)).to eq([ 20_000, 20_000 ])
    expect([ unloaded, loaded ].map(&:remaining_basis_cents)).to eq([ 80_000, 80_000 ])
  end
end
