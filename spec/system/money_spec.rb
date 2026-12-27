require "rails_helper"

RSpec.describe "Money", type: :system do
  let!(:user) { create(:user) }
  let!(:property) { create(:property, entity: user.default_entity, address: "742 Evergreen Terrace") }
  let!(:unit) { create(:rentable_unit, property: property, name: "Unit 1") }
  let!(:party) { create(:party, entity: user.default_entity, display_name: "Homer Simpson") }
  let!(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2025, 1, 1)) }
  let!(:rent_term) { create(:rent_term, tenancy: tenancy, amount_cents: 120_000, effective_from: Date.new(2025, 1, 1)) }

  before do
    Accounting::ChartOfAccounts.ensure_for(user.default_entity)
    create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant")

    visit new_session_path
    fill_in "email", with: user.email
    fill_in "password", with: "password"
    click_on "Sign in"
    expect(page).to have_button("Sign out")
  end

  it "displays cross-portfolio financial activity and supports property and year filtering", :js do
    # Record payment
    Receipts::CreateService.call(
      tenancy: tenancy,
      payer_party: party,
      amount_cents: 120_000,
      received_on: Date.new(2025, 6, 1),
      payment_method: "check"
    )

    # Record expense
    Expenses::CreateService.call(
      property: property,
      expense_kind: "repairs",
      amount_cents: 45_000,
      paid_on: Date.new(2025, 7, 15),
      vendor_name: "Ace Plumbing",
      description: "Sink repair"
    )

    visit money_path

    expect(page).to have_text("Money")
    expect(page).to have_link("Activity")
    expect(page).to have_link("Receipts")
    expect(page).to have_link("Expenses")

    # Select year 2025 (auto-submits without clicking Apply)
    select "2025", from: "ma-year"
    expect(page).to have_current_path(/year=2025/)

    expect(page).to have_text("742 Evergreen Terrace")
    expect(page).to have_text("Payment")
    expect(page).to have_text("Sink repair")
    expect(page).to have_text("1,200.00")
    expect(page).to have_text("450.00")

    # Filter by property (auto-submits without clicking Apply)
    select "742 Evergreen Terrace", from: "ma-property"
    expect(page).to have_current_path(/property_id=#{property.id}/)

    expect(page).to have_text("742 Evergreen Terrace")

    # Navigate to Receipts tab
    click_on "Receipts"
    expect(page).to have_text("Homer Simpson")
    expect(page).to have_text("$1,200.00")
    expect(page).to have_text("Check")

    # Navigate to Expenses tab
    click_on "Expenses"
    expect(page).to have_text("Ace Plumbing")
    expect(page).to have_text("Repairs")
    expect(page).to have_text("$450.00")

    # Click on Expense row to view expense details
    click_on "Ace Plumbing"
    expect(page).to have_css("h1", text: "Ace Plumbing")
    expect(page).to have_text("Sink repair")
    expect(page).to have_text("$450.00")
    expect(page).to have_link("742 Evergreen Terrace")

    # Navigate from Expense to Property Workspace -> Activity tab
    click_on "742 Evergreen Terrace"
    expect(page).to have_text("Units")
    click_on "Activity"
    expect(page).to have_css(".yn-tab[aria-current='page']", text: "Activity", wait: 5)
    expect(page).to have_current_path(property_activity_path(property))

    select "2025", from: "pa-year"
    click_on "Apply"
    expect(page).to have_text("Sink repair")

    # Click on Journal link to inspect double-entry ledger postings
    within("tr", text: "Sink repair") do
      click_link "Journal"
    end
    expect(page).to have_text("Journal entry")
    expect(page).to have_text("Repairs")
    expect(page).to have_text("$450.00")
  end

  it "totals the filtered period and finds single receipts and expenses by filter" do
    Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "rent",
      amount_cents: 120_000,
      charge_date: Date.current
    )
    Receipts::CreateService.call(
      tenancy: tenancy,
      payer_party: party,
      amount_cents: 120_000,
      received_on: Date.current,
      payment_method: "check",
      external_reference: "CHK-4242"
    )
    Expenses::CreateService.call(
      property: property,
      expense_kind: "repairs",
      amount_cents: 45_000,
      paid_on: Date.current,
      vendor_name: "Ace Plumbing",
      description: "Sink repair"
    )

    # Money Activity answers "how much came in this period".
    visit money_path
    expect(page).to have_text("Income")
    expect(page).to have_text("Expenses")
    expect(page).to have_text("Net income")
    expect(page).to have_text("Net cash movement")
    expect(page).to have_text("$1,200.00")
    expect(page).to have_text("$450.00")
    expect(page).to have_text("$750.00")

    # Receipts: search narrows the list, and the filter lives in the URL.
    visit receipts_path
    expect(page).to have_text("Total received")
    fill_in "rc-search", with: "CHK-4242"
    click_on "Apply"
    expect(page).to have_current_path(/search=CHK-4242/)
    expect(page).to have_text("Homer Simpson")
    expect(page).to have_text("$1,200.00")

    fill_in "rc-search", with: "nobody"
    click_on "Apply"
    expect(page).to have_text("No receipts match these filters")
    within(".yn-empty") { click_on "Clear filters" }
    expect(page).to have_current_path(receipts_path)
    expect(page).to have_text("Homer Simpson")

    # Expenses: category and property filters, with a filtered total.
    visit expenses_path
    select "Utilities", from: "ex-category"
    click_on "Apply"
    expect(page).to have_text("No expenses match these filters")

    within(".yn-empty") { click_on "Clear filters" }
    select "Repairs", from: "ex-category"
    select "742 Evergreen Terrace", from: "ex-property"
    click_on "Apply"
    expect(page).to have_text("Ace Plumbing")
    expect(page).to have_text("Total paid")
    expect(page).to have_text("$450.00")
  end

  it "keeps account ledger property and tenancy filters compatible when auto-submitting", :js do
    property_b = create(:property, entity: user.default_entity, address: "200 Oak Ave")
    cash = user.default_entity.accounts.find_by!(key: "cash")

    visit account_path(cash, property_id: property.id, tenancy_id: tenancy.id)
    expect(page).to have_css("h1", text: cash.name)
    expect(find("#acct-property").value).to eq(property.id.to_s)
    expect(find("#acct-tenancy").value).to eq(tenancy.id.to_s)

    # Switching to property B clears the incompatible tenancy from property A instead of 404ing
    select "200 Oak Ave", from: "acct-property"
    expect(page).to have_current_path(/property_id=#{property_b.id}/)
    expect(page).to have_css("h1", text: cash.name)
    expect(find("#acct-property").value).to eq(property_b.id.to_s)
    expect(find("#acct-tenancy").value).to eq("")

    # Selecting property A's tenancy while property B is active syncs property back to A instead of 404ing
    select "742 Evergreen Terrace · #{unit.display_name}", from: "acct-tenancy"
    expect(page).to have_current_path(/tenancy_id=#{tenancy.id}/)
    expect(page).to have_css("h1", text: cash.name)
    expect(find("#acct-property").value).to eq(property.id.to_s)
    expect(find("#acct-tenancy").value).to eq(tenancy.id.to_s)
  end
end
