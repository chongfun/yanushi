require "rails_helper"

RSpec.describe DepreciationEntry, type: :model do
  let(:entity) { create(:entity) }
  let(:other_entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let!(:asset) do
    CapitalAssets::CreateService.call(
      property: property,
      description: "Commercial Elevator",
      asset_class: "commercial_building",
      placed_in_service_on: Date.new(2025, 3, 1),
      cost: "10000.00",
      recovery_years: "10"
    ).value!.data[:capital_asset]
  end

  it "validates year alignment, active asset eligibility, unique year, and remaining basis cap" do
    mismatch_year = described_class.new(
      capital_asset: asset, tax_year: 2025, amount_cents: 100_000, occurred_on: Date.new(2026, 1, 1)
    )
    expect(mismatch_year).not_to be_valid
    expect(mismatch_year.errors[:occurred_on]).to include("year must match tax year 2025")

    pre_service = described_class.new(
      capital_asset: asset, tax_year: 2024, amount_cents: 100_000, occurred_on: Date.new(2024, 12, 31)
    )
    expect(pre_service).not_to be_valid
    expect(pre_service.errors[:tax_year]).to include("cannot precede asset placed-in-service year (2025)")

    over_basis = described_class.new(
      capital_asset: asset, tax_year: 2025, amount_cents: 1_500_000, occurred_on: Date.new(2025, 12, 31)
    )
    expect(over_basis).not_to be_valid
    expect(over_basis.errors[:amount_cents].first).to include("exceeds remaining depreciable basis")

    cross_entity = described_class.new(
      entity: other_entity, capital_asset: asset, tax_year: 2025, amount_cents: 100_000, occurred_on: Date.new(2025, 12, 31)
    )
    expect(cross_entity).not_to be_valid
    expect(cross_entity.errors[:capital_asset]).to include("must belong to the same entity")

    res = DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: 2025, amount: "1000.00")
    expect(res).to be_success
    entry = res.value!.data[:depreciation_entry]
    expect(entry.accounting_entity).to eq(entity)
    expect(entry).to be_posted
    expect(entry).to be_active
    expect(entry).not_to be_voided

    dup_year = described_class.new(
      capital_asset: asset, tax_year: 2025, amount_cents: 50_000, occurred_on: Date.new(2025, 12, 31)
    )
    expect(dup_year).not_to be_valid
    expect(dup_year.errors[:tax_year]).to include("already has an active depreciation entry for this asset")

    entry.update(amount_cents: 200_000, voided_at: Time.current, posted_at: Time.current)
    expect(entry.errors[:amount_cents]).to be_present
    expect(entry.errors[:voided_at]).to be_present
    expect(entry.errors[:posted_at]).to be_present

    entry.reload
    expect(entry.update(amount_cents: 200_000)).to be(false)
    expect(entry.errors[:amount_cents]).to be_present
    expect(entry.errors[:voided_at]).to be_empty

    expect { entry.destroy }.not_to change(described_class, :count)
    expect(entry.errors[:base]).to include("Cannot delete a posted depreciation entry. Void it instead.")
  end

  it "handles blank records, voided assets, and unposted updates/destruction" do
    blank = described_class.new
    expect(blank).not_to be_valid
    expect(blank.accounting_entity).to be_nil

    draft = described_class.create!(
      capital_asset: asset,
      tax_year: 2026,
      amount_cents: 50_000,
      occurred_on: Date.new(2026, 12, 31)
    )
    draft.update!(amount_cents: 60_000)
    expect(draft.reload.amount_cents).to eq(60_000)
    expect { draft.destroy! }.to change(described_class, :count).by(-1)

    CapitalAssets::VoidService.call(capital_asset: asset, entity: entity)
    on_voided = described_class.new(
      capital_asset: asset.reload,
      tax_year: 2025,
      amount_cents: 10_000,
      occurred_on: Date.new(2025, 12, 31)
    )
    expect(on_voided).not_to be_valid
    expect(on_voided.errors[:capital_asset]).to include("must be active to record depreciation")
  end

  it "rejects depreciation for tax years after the asset disposal year" do
    disposed_asset = CapitalAssets::CreateService.call(
      property: property,
      description: "Disposed Generator",
      asset_class: "appliance_equipment",
      placed_in_service_on: Date.new(2025, 1, 10),
      disposed_on: Date.new(2025, 7, 1),
      cost: "5000.00"
    ).value!.data[:capital_asset]

    in_disposal_year = described_class.new(
      capital_asset: disposed_asset,
      tax_year: 2025,
      amount_cents: 50_000,
      occurred_on: Date.new(2025, 12, 31)
    )
    expect(in_disposal_year).to be_valid

    after_disposal = described_class.new(
      capital_asset: disposed_asset,
      tax_year: 2026,
      amount_cents: 50_000,
      occurred_on: Date.new(2026, 12, 31)
    )
    expect(after_disposal).not_to be_valid
    expect(after_disposal.errors[:tax_year]).to include("cannot be after asset disposal year (2025)")

    missing_year = described_class.new(
      capital_asset: disposed_asset,
      tax_year: nil,
      amount_cents: 50_000,
      occurred_on: Date.new(2025, 12, 31)
    )
    expect(missing_year).not_to be_valid
    expect(missing_year.errors[:tax_year]).to include("can't be blank")
  end
end
