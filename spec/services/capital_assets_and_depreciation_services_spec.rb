require "rails_helper"

RSpec.describe "CapitalAssets and DepreciationEntries Services", type: :service do
  let(:entity) { create(:entity) }
  let(:other_entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:foreign_property) { create(:property, entity: other_entity) }

  describe CapitalAssets::CreateService do
    it "posts Dr fixed_assets / Cr payment_account and validates inputs" do
      expect(described_class.call(property: nil, description: "X", asset_class: "other", placed_in_service_on: Date.current).failure.code).to eq(:invalid_input)
      expect(described_class.call(property: property, description: "  ", asset_class: "other", placed_in_service_on: Date.current).failure.code).to eq(:invalid_input)
      expect(described_class.call(property: foreign_property, entity: entity, description: "Roof", asset_class: "other", placed_in_service_on: Date.current).failure.code).to eq(:ownership_mismatch)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: "bad-date", cost: "100").failure.code).to eq(:invalid_input)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, disposed_on: "bad-date", cost: "100").failure.code).to eq(:invalid_input)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "0").failure.code).to eq(:invalid_amount)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "100", land_basis: "-10").failure.code).to eq(:invalid_amount)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "100", land_basis: "200").failure.code).to eq(:invalid_amount)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "100", recovery_years: "0").failure.code).to eq(:invalid_input)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "100", payment_account_id: 999_999).failure.code).to eq(:validation_error)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost_cents: "bad").failure.code).to eq(:invalid_amount)

      entity.update!(books_closed_through: Date.new(2025, 12, 31))
      expect(described_class.call(
        property: property, description: "Closed Roof", asset_class: "other",
        placed_in_service_on: Date.new(2025, 5, 1), cost: "1000", recovery_years: 10
      ).failure.code).to eq(:period_closed)
      entity.update!(books_closed_through: nil)

      res = described_class.call(
        property: property,
        description: "Rental Building Purchase",
        asset_class: "residential_building",
        placed_in_service_on: Date.new(2025, 1, 10),
        cost: "325000.00",
        land_basis: "50000.00",
        payment_account_id: entity.default_operating_account.id,
        vendor_name: "Escrow Title Co",
        external_reference: "CLOSING-2025"
      )
      expect(res).to be_success

      asset = res.value!.data[:capital_asset]
      entry = res.value!.data[:journal_entry]
      expect(asset.cost_cents).to eq(32_500_000)
      expect(asset.land_basis_cents).to eq(5_000_000)
      expect(asset.depreciable_basis_cents).to eq(27_500_000)
      expect(entry.event_type).to eq("capital_asset_acquired")
      expect(entry.postings.find_by!(account: entity.accounts.find_by!(key: "fixed_assets")).amount_cents).to eq(32_500_000)
      expect(entry.postings.find_by!(account: entity.default_operating_account).amount_cents).to eq(-32_500_000)
    end
  end

  describe "DepreciationEntries & CapitalAssets lifecycle (void, correct, closed periods)" do
    let!(:asset) do
      CapitalAssets::CreateService.call(
        property: property,
        description: "New HVAC Unit",
        asset_class: "appliance_equipment",
        placed_in_service_on: Date.new(2025, 6, 1),
        cost: "5000.00"
      ).value!.data[:capital_asset]
    end

    it "creates and voids depreciation entries and blocks asset void/correct while active depreciation exists" do
      expect(DepreciationEntries::CreateService.call(capital_asset: nil, tax_year: 2025, amount: "500.00").failure.code).to eq(:invalid_input)
      expect(DepreciationEntries::CreateService.call(capital_asset: asset, entity: other_entity, tax_year: 2025, amount: "500.00").failure.code).to eq(:not_found)
      expect(DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: 1800, amount: "500.00").failure.code).to eq(:invalid_input)
      expect(DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: 2025, amount: "0").failure.code).to eq(:invalid_amount)
      expect(DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: 2025, amount: "500.00", occurred_on: "bad").failure.code).to eq(:invalid_input)

      dep_res = DepreciationEntries::CreateService.call(
        capital_asset: asset,
        tax_year: 2025,
        amount_cents: 50_000,
        memo: "Half-year 5yr MACRS"
      )
      expect(dep_res).to be_success

      # Duplicate year & closed period failures
      expect(DepreciationEntries::CreateService.call(
        capital_asset: asset, tax_year: 2025, amount: 200.5, occurred_on: Date.new(2025, 12, 15)
      ).failure.code).to eq(:validation_error)

      entity.update!(books_closed_through: Date.new(2026, 12, 31))
      expect(DepreciationEntries::CreateService.call(
        capital_asset: asset, tax_year: 2026, amount: 200.5, occurred_on: Date.new(2026, 12, 31)
      ).failure.code).to eq(:period_closed)
      entity.update!(books_closed_through: nil)
      dep = dep_res.value!.data[:depreciation_entry]
      expect(asset.reload.accumulated_depreciation_cents).to eq(50_000)
      expect(asset.remaining_basis_cents).to eq(450_000)

      # Void/Correct asset blocked while active depreciation exists
      expect(CapitalAssets::VoidService.call(capital_asset: asset, entity: entity).failure.code).to eq(:active_depreciation)
      expect(CapitalAssets::CorrectService.call(capital_asset: asset, entity: entity, cost: "6000.00").failure.code).to eq(:active_depreciation)

      # Closed period blocks voiding depreciation
      entity.update!(books_closed_through: Date.new(2025, 12, 31))
      expect(DepreciationEntries::VoidService.call(depreciation_entry: dep, entity: entity).failure.code).to eq(:period_closed)
      entity.update!(books_closed_through: nil)

      expect(DepreciationEntries::VoidService.call(depreciation_entry: nil).failure.code).to eq(:invalid_input)
      expect(DepreciationEntries::VoidService.call(depreciation_entry: dep, entity: other_entity).failure.code).to eq(:not_found)
      expect(DepreciationEntries::VoidService.call(depreciation_entry: dep, entity: entity)).to be_success
      expect(dep.reload).to be_voided
      expect(DepreciationEntries::VoidService.call(depreciation_entry: dep)).to be_success

      expect(CapitalAssets::VoidService.call(capital_asset: nil).failure.code).to eq(:invalid_input)
      expect(CapitalAssets::VoidService.call(capital_asset: asset, entity: other_entity).failure.code).to eq(:not_found)
      expect(CapitalAssets::CorrectService.call(capital_asset: nil).failure.code).to eq(:invalid_input)
      expect(CapitalAssets::CorrectService.call(capital_asset: asset, entity: other_entity).failure.code).to eq(:not_found)

      entity.update!(books_closed_through: Date.new(2025, 12, 31))
      expect(CapitalAssets::VoidService.call(capital_asset: asset).failure.code).to eq(:period_closed)
      expect(CapitalAssets::CorrectService.call(capital_asset: asset, vendor_name: "Blocked").failure.code).to eq(:period_closed)
      entity.update!(books_closed_through: nil)

      # Header-only correction preserves cost/land/recovery_years
      cor_header = CapitalAssets::CorrectService.call(
        capital_asset: asset,
        entity: entity,
        vendor_name: "Updated Vendor LLC",
        external_reference: "INV-2025"
      )
      expect(cor_header).to be_success
      mid_rep = cor_header.value!.data[:replacement]
      expect(mid_rep.cost_cents).to eq(500_000)

      # Now invalid replacement rolls back cleanly
      expect(CapitalAssets::CorrectService.call(capital_asset: mid_rep, cost: "0").failure.code).to eq(:invalid_amount)

      # Correction changing cost and description
      cor_res = CapitalAssets::CorrectService.call(
        capital_asset: mid_rep.reload,
        entity: entity,
        cost: "6000.00",
        description: "Updated HVAC + Ductwork"
      )
      expect(cor_res).to be_success
      rep = cor_res.value!.data[:replacement]
      expect(mid_rep.reload).to be_voided
      expect(mid_rep).to be_superseded
      expect(rep.cost_cents).to eq(600_000)

      expect(CapitalAssets::VoidService.call(capital_asset: rep, entity: entity)).to be_success
      expect(CapitalAssets::VoidService.call(capital_asset: rep, entity: entity)).to be_success
      expect(rep.reload).to be_voided
      expect(CapitalAssets::CorrectService.call(capital_asset: rep, cost: "7000.00").failure.code).to eq(:already_voided)
    end
  end
end
