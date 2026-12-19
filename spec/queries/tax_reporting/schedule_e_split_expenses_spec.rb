require "rails_helper"

RSpec.describe "Schedule E Reporting for Split Expenses", type: :query do
  let(:entity) { create(:entity) }
  let(:prop_a) { create(:property, entity: entity, address: "100 Alpha St") }
  let(:prop_b) { create(:property, entity: entity, address: "200 Beta St") }
  let(:operating) { entity.default_operating_account }
  let(:escrow_asset) { entity.accounts.find_by!(key: "escrow_asset") }

  before do
    create(:property_tax_profile, property: prop_a, tax_year: 2026)
    create(:property_tax_profile, property: prop_b, tax_year: 2026)
  end

  it "reports only deductible expense lines on Schedule E and excludes principal and escrow funding" do
    # 1. Record PITI payment ($2,500): $800 principal, $1,200 mortgage interest, $500 escrow funding
    expect(Expenses::CreateService.call(
      entity: entity,
      payment_account: operating,
      paid_on: Date.new(2026, 2, 1),
      lines: [
        { property: prop_a, line_kind: "mortgage_principal", amount: "800.00" },
        { property: prop_a, line_kind: "mortgage_interest", amount: "1200.00" },
        { property: prop_a, line_kind: "escrow_funding", amount: "500.00" }
      ]
    )).to be_success

    # 2. Record escrow disbursement ($450 taxes) paid from lender escrow_asset
    expect(Expenses::CreateService.call(
      property: prop_a,
      expense_kind: "taxes",
      payment_account: escrow_asset,
      paid_on: Date.new(2026, 4, 10),
      amount: "450.00"
    )).to be_success

    # 3. Record shared umbrella insurance ($1,000) split $600 to A, $400 to B
    expect(Expenses::CreateService.call(
      entity: entity,
      payment_account: operating,
      paid_on: Date.new(2026, 5, 1),
      lines: [
        { property: prop_a, line_kind: "insurance", amount: "600.00" },
        { property: prop_b, line_kind: "insurance", amount: "400.00" }
      ]
    )).to be_success

    se_a = TaxReporting::ScheduleEQuery.call(property: prop_a, tax_year: 2026)
    se_b = TaxReporting::ScheduleEQuery.call(property: prop_b, tax_year: 2026)

    expect(se_a.review_items).to be_empty
    expect(se_a.expenses_by_category_cents[:mortgage_interest]).to eq(120_000)
    expect(se_a.expenses_by_category_cents[:taxes]).to eq(45_000)
    expect(se_a.expenses_by_category_cents[:insurance]).to eq(60_000)
    expect(se_a.total_expenses_cents).to eq(225_000)

    expect(se_b.review_items).to be_empty
    expect(se_b.expenses_by_category_cents[:insurance]).to eq(40_000)
    expect(se_b.total_expenses_cents).to eq(40_000)
  end
end
