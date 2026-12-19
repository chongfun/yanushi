require "rails_helper"
require "hexapdf"

RSpec.describe "Schedule E Line 18 Depreciation, PDF Export, and NOI vs Net Income", type: :query do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:party) { create(:party, entity: entity) }
  let!(:tenancy) do
    t = create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2025, 1, 1))
    create(:tenancy_party, tenancy: t, party: party)
    t
  end

  before do
    create(:property_tax_profile, property: property, tax_year: 2025, schedule_e_property_type: "single_family_residence")
  end

  it "excludes CapEx outflows from Schedule E Line 14 repairs, includes Line 18 depreciation in Schedule E/PDF and Net Income, and excludes depreciation from NOI" do
    # 1. Rent charge ($10,000 accrual income), rent receipt ($10,000 cash/Schedule E), & repairs ($1,000)
    expect(Charges::CreateService.call(
      tenancy: tenancy, charge_kind: "other", charge_date: Date.new(2025, 6, 1),
      due_on: Date.new(2025, 6, 1), amount: "10000.00", description: "June Lease Charge"
    )).to be_success

    expect(Receipts::CreateService.call(
      tenancy: tenancy, payer_party: party, received_on: Date.new(2025, 6, 1),
      payment_method: "ach", amount: "10000.00"
    )).to be_success

    expect(Expenses::CreateService.call(
      property: property, expense_kind: "repairs", paid_on: Date.new(2025, 6, 15), amount: "1000.00"
    )).to be_success

    # 2. Capital improvement: New Roof ($15,000) -> does NOT hit Line 14 repairs or create review items
    roof = CapitalAssets::CreateService.call(
      property: property,
      description: "Architectural Shingle Roof",
      asset_class: "residential_building",
      placed_in_service_on: Date.new(2025, 7, 1),
      cost: "15000.00"
    ).value!.data[:capital_asset]

    # 3. Record 2025 depreciation ($250.00) -> flows to Line 18
    expect(DepreciationEntries::CreateService.call(
      capital_asset: roof, tax_year: 2025, amount: "250.00"
    )).to be_success

    # Schedule E query verifies Line 14 = $1,000, Line 18 = $250, Total = $1,250, Net = $8,750, Review items = empty
    se = TaxReporting::ScheduleEQuery.call(property: property, tax_year: 2025)
    expect(se.review_items).to be_empty
    expect(se.expenses_by_category_cents[:repairs]).to eq(100_000)
    expect(se.expenses_by_category_cents[:depreciation_expense]).to eq(25_000)
    expect(se.total_expenses_cents).to eq(125_000)
    expect(se.net_income_cents).to eq(875_000)

    # Filled 2025 Schedule E PDF populates Line 18
    gen = ScheduleEGenerator.new(property, 2025)
    pdf_bytes = gen.call
    doc = HexaPDF::Document.new(io: StringIO.new(pdf_bytes))
    field_name = gen.send(:field_map)[:depreciation_expense]
    expect(doc.acro_form.field_by_name(field_name).field_value.to_s).to eq("250")

    # PropertySummaryQuery & PortfolioSummaryQuery: NOI excludes depreciation ($10,000 - $1,000 = $9,000)
    # while Total Expenses ($1,250) and Net Income ($8,750) include it
    prop_sum = Accounting::PropertySummaryQuery.call(property: property, year: 2025)
    expect(prop_sum.operating_expenses_cents).to eq(100_000)
    expect(prop_sum.depreciation_expenses_cents).to eq(25_000)
    expect(prop_sum.net_operating_income_cents).to eq(900_000)
    expect(prop_sum.total_expenses_cents).to eq(125_000)
    expect(prop_sum.net_income_cents).to eq(875_000)

    port_sum = Accounting::PortfolioSummaryQuery.call(entity: entity, year: 2025)
    expect(port_sum.operating_expenses_cents).to eq(100_000)
    expect(port_sum.depreciation_expenses_cents).to eq(25_000)
    expect(port_sum.total_expenses_cents).to eq(125_000)
    expect(port_sum.net_income_cents).to eq(875_000)

    # ActivityProjector projects CapEx outflow and Depreciation row cleanly
    activity = Accounting::PropertyLedgerQuery.call(property: property, year: 2025)
    labels = activity.map(&:label)
    expect(labels).to include("Capital Improvement", "Depreciation Expense")
  end
end
