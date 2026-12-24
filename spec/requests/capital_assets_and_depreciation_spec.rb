require "rails_helper"

RSpec.describe "Capital Assets and Depreciation Workflows", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:property) { create(:property, entity: entity) }

  before do
    sign_in_as(user)
    create(:property_tax_profile, property: property, tax_year: 2025, schedule_e_property_type: "single_family_residence")
  end

  it "supports creating, showing, correcting, voiding capital assets and posting/voiding Line 18 depreciation" do
    get property_tax_path(property, year: 2025)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Capital assets and depreciation")

    get new_property_capital_asset_path(property)
    expect(response).to have_http_status(:ok)

    # Invalid create returns 422
    post property_capital_assets_path(property), params: {
      capital_asset: { description: "", asset_class: "appliance_equipment", cost: "0", placed_in_service_on: "2025-05-01" }
    }
    expect(response).to have_http_status(:unprocessable_content)
    failed_page = Nokogiri::HTML(response.body)
    expect(failed_page.css("form [role=alert]").size).to eq(1)
    expect(failed_page.css("#flash-messages [role=alert]")).to be_empty

    # Create Capital Asset
    unit = create(:rentable_unit, property: property, name: "Unit 1")
    post property_capital_assets_path(property), params: {
      capital_asset: {
        description: "Stainless Fridge",
        rentable_unit_id: unit.id,
        asset_class: "appliance_equipment",
        cost: "2000.00",
        land_basis: "0.00",
        placed_in_service_on: "2025-06-01",
        payment_account_id: entity.default_operating_account.id,
        vendor_name: "Appliance Direct"
      }
    }
    asset = property.capital_assets.order(:id).last!
    expect(response).to redirect_to(property_capital_asset_path(property, asset))

    get property_capital_asset_path(property, asset, year: 2025)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Stainless Fridge")

    # Property tax tab now shows inline 2025 depreciation form
    get property_tax_path(property, year: 2025)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Stainless Fridge")

    # Invalid depreciation post redirects with alert
    post property_capital_asset_depreciation_entries_path(property, asset), params: {
      depreciation_entry: { tax_year: 0, amount: "0" }
    }
    expect(response).to redirect_to(property_tax_path(property, year: Date.current.year))

    # Post 2025 Line 18 depreciation
    post property_capital_asset_depreciation_entries_path(property, asset), params: {
      depreciation_entry: { tax_year: 2025, amount: "216.67", memo: "2025 MACRS" }
    }
    expect(response).to redirect_to(property_tax_path(property, year: 2025))
    entry = asset.depreciation_entries.last!

    get schedule_e_property_path(property, year: 2025)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("$216.67")

    # Void asset while active depreciation exists redirects with alert
    post void_property_capital_asset_path(property, asset)
    expect(response).to redirect_to(property_capital_asset_path(property, asset))

    # Void depreciation fails when period is closed, succeeds once reopened
    entity.update!(books_closed_through: Date.new(2025, 12, 31))
    post void_depreciation_entry_path(entry)
    expect(response).to redirect_to(property_tax_path(property, year: 2025))
    entity.update!(books_closed_through: nil)

    post void_depreciation_entry_path(entry)
    expect(response).to redirect_to(property_tax_path(property, year: 2025))
    expect(entry.reload).to be_voided

    # Correct capital asset with unit + explicit fields
    get correction_property_capital_asset_path(property, asset)
    expect(response).to have_http_status(:ok)

    post correct_property_capital_asset_path(property, asset), params: {
      capital_asset: { description: "Invalid", cost: "0" }
    }
    expect(response).to have_http_status(:unprocessable_content)

    reserve_account = create(:account, :operating_cash, entity: entity, name: "Reserve Checking")
    post correct_property_capital_asset_path(property, asset), params: {
      capital_asset: {
        description: "Stainless Fridge + Extended Warranty",
        rentable_unit_id: unit.id,
        asset_class: "appliance_equipment",
        cost: "2200.00",
        land_basis: "0.00",
        placed_in_service_on: "2025-06-01",
        payment_account_id: reserve_account.id,
        vendor_name: "Best Buy",
        external_reference: "INV-1"
      }
    }
    rep = property.capital_assets.order(:id).last!
    expect(response).to redirect_to(property_capital_asset_path(property, rep))
    expect(rep.cost_cents).to eq(220_000)
    expect(rep.payment_account).to eq(reserve_account)
    rep_entry = rep.journal_entries.find_by!(event_type: "capital_asset_acquired")
    expect(rep_entry.postings.find_by!(account: reserve_account).amount_cents).to eq(-220_000)

    # Corrected asset cannot be corrected again
    get correction_property_capital_asset_path(property, asset)
    expect(response).to redirect_to(property_capital_asset_path(property, asset))

    post correct_property_capital_asset_path(property, asset), params: { capital_asset: { description: "Blocked" } }
    expect(response).to redirect_to(property_capital_asset_path(property, asset))

    # Void corrected asset
    post void_property_capital_asset_path(property, rep)
    expect(response).to redirect_to(property_tax_path(property, year: 2025))
    expect(rep.reload).to be_voided
  end

  it "preserves and updates disposed_on when correcting a disposed capital asset" do
    post property_capital_assets_path(property), params: {
      capital_asset: {
        description: "Patio Heater",
        asset_class: "appliance_equipment",
        cost: "1000.00",
        placed_in_service_on: "2025-01-10",
        disposed_on: "2025-10-15",
        payment_account_id: entity.default_operating_account.id
      }
    }
    asset = property.capital_assets.order(:id).last!
    expect(asset.disposed_on).to eq(Date.new(2025, 10, 15))

    post correct_property_capital_asset_path(property, asset), params: {
      capital_asset: {
        description: "Patio Heater (Renamed)",
        asset_class: "appliance_equipment",
        cost: "1000.00",
        placed_in_service_on: "2025-01-10",
        payment_account_id: entity.default_operating_account.id
      }
    }
    preserved_rep = property.capital_assets.order(:id).last!
    expect(response).to redirect_to(property_capital_asset_path(property, preserved_rep))
    expect(preserved_rep.disposed_on).to eq(Date.new(2025, 10, 15))

    post correct_property_capital_asset_path(property, preserved_rep), params: {
      capital_asset: {
        description: "Patio Heater (Updated Disposal)",
        asset_class: "appliance_equipment",
        cost: "1000.00",
        placed_in_service_on: "2025-01-10",
        disposed_on: "2025-11-20",
        payment_account_id: entity.default_operating_account.id
      }
    }
    updated_rep = property.capital_assets.order(:id).last!
    expect(response).to redirect_to(property_capital_asset_path(property, updated_rep))
    expect(updated_rep.disposed_on).to eq(Date.new(2025, 11, 20))
  end

  it "keeps an inactive original payment account in the correction selector and excludes it from new asset forms" do
    retired_account = create(:account, :operating_cash, entity: entity, name: "Retired Checking")
    asset = CapitalAssets::CreateService.call(
      property: property,
      description: "Backup Sump Pump",
      asset_class: "appliance_equipment",
      placed_in_service_on: Date.new(2025, 2, 1),
      cost: "800.00",
      payment_account: retired_account
    ).value!.data[:capital_asset]

    retired_account.update!(active: false)

    get new_property_capital_asset_path(property)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(retired_account.select_label)

    get correction_property_capital_asset_path(property, asset)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(%(selected="selected" value="#{retired_account.id}">#{retired_account.select_label}</option>))
    expect(response.body).to include("Original account is inactive. Choose an active account or reactivate it before saving.")

    expect do
      post correct_property_capital_asset_path(property, asset), params: {
        capital_asset: {
          description: "Backup Sump Pump (Renamed)",
          asset_class: "appliance_equipment",
          cost: "800.00",
          placed_in_service_on: "2025-02-01",
          payment_account_id: retired_account.id
        }
      }
    end.not_to change(CapitalAsset, :count)

    expect(response).to have_http_status(:unprocessable_content)
    expect(asset.reload).not_to be_voided
    expect(response.body).to include("Original account is inactive.")
  end

  it "suppresses post-disposal depreciation controls and rejects posting for years after disposal" do
    asset = CapitalAssets::CreateService.call(
      property: property,
      description: "Deck Canopy",
      asset_class: "appliance_equipment",
      placed_in_service_on: Date.new(2025, 1, 10),
      disposed_on: Date.new(2025, 10, 15),
      cost: "1000.00"
    ).value!.data[:capital_asset]

    get property_tax_path(property, year: 2025)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(property_capital_asset_depreciation_entries_path(property, asset))

    get property_tax_path(property, year: 2026)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(property_capital_asset_depreciation_entries_path(property, asset))

    expect do
      post property_capital_asset_depreciation_entries_path(property, asset), params: {
        depreciation_entry: { tax_year: 2026, amount: "100.00" }
      }
    end.not_to change(DepreciationEntry, :count)

    expect(response).to redirect_to(property_tax_path(property, year: 2026))
    expect(flash[:alert]).to include("cannot be after asset disposal year (2025)")
  end
end
