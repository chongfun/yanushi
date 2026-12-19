require "rails_helper"

RSpec.describe "Charges UI", type: :system do
  let(:user) { create(:user) }
  let(:property) { create(:property, entity: user.default_entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:party) { create(:party, entity: user.default_entity, display_name: "Jane Tenant") }
  let!(:tenancy) do
    create(:tenancy,
      rentable_unit: unit,
      commencement_date: Date.current - 2.months,
      termination_date: Date.current + 10.months
    )
  end
  let!(:tenancy_party) do
    create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant", effective_from: tenancy.commencement_date)
  end
  let!(:rent_term) do
    create(:rent_term,
      tenancy: tenancy,
      amount_cents: 150_000,
      effective_from: tenancy.commencement_date,
      due_day: 1
    )
  end

  before do
    Accounting::ChartOfAccounts.ensure_for(user.default_entity)
    visit new_session_path
    fill_in "email", with: user.email
    fill_in "password", with: "password"
    click_on "Sign in"
    expect(page).to have_button("Sign out")
  end

  it "allows creating a manual late fee charge via standalone form in real Turbo browser", :js do
    visit new_tenancy_charge_path(tenancy)

    expect(page).to have_content("Add charge")
    within("form#charge-form") do
      select "Late fee", from: "Charge type"
    end
    page.execute_script("document.getElementById('charge-amount').value = '50.00'")
    page.execute_script("document.getElementById('charge-desc').value = 'Late payment fee'")
    page.execute_script("document.querySelector('form#charge-form').requestSubmit()")

    expect(page).to have_content("Charge was successfully created.")
    expect(page).to have_current_path(tenancy_path(tenancy))
    expect(page).to have_css("#tenancy_activity", text: "Late payment fee")
  end

  it "voids a charge from its detail page", :js do
    charge = Charges::CreateFeeService.call(
      tenancy: tenancy,
      charge_kind: "late_fee",
      amount_cents: 5000,
      charge_date: Date.current,
      due_on: Date.current,
      description: "Late payment fee"
    ).value!.data[:charge]

    visit charge_path(charge)
    expect(page).to have_content("$50.00")
    expect(page).to have_css("html[data-turbo-confirm-ready='true']", visible: :all)

    find("summary", text: "More").click
    click_on "Void charge…"
    expect(page).to have_css("#confirm-modal[open]")
    within("#confirm-modal") do
      expect(page).to have_text("Void this charge?")
      click_button "Confirm"
    end

    expect(page).to have_content("was successfully voided")
    expect(charge.reload).to be_voided
  end

  it "forgives part of a charge and voids the forgiveness from the charge page", :js do
    charge = Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "other",
      amount_cents: 10_000,
      charge_date: Date.current - 5.days,
      description: "Key replacement"
    ).value!.data[:charge]

    visit charge_path(charge)

    find("summary", text: "Forgive part of this charge").click
    fill_in "Amount to forgive ($)", with: "12.34"
    fill_in "Memo (optional)", with: "Goodwill"
    click_button "Forgive amount"

    expect(page).to have_content("Forgave $12.34 of this charge.")
    within("#forgiveness") do
      expect(page).to have_content("Goodwill")
      expect(page).to have_content("Active")
      click_button "Void"
    end

    within("#confirm-modal") do
      expect(page).to have_text("Void this forgiveness?")
      click_button "Confirm"
    end

    expect(page).to have_content("Forgiveness voided. That amount is owed again.")
    expect(charge.waivers.first.reload).to be_voided
    expect(tenancy.balance_cents).to eq(10_000)
  end
end
