require "rails_helper"

RSpec.describe "Reports", type: :system do
  let!(:user) { create(:user) }
  let!(:prop1) { create(:property, entity: user.default_entity, address: "123 Main St") }
  let!(:prop2) { create(:property, entity: user.default_entity, address: "742 Evergreen Terrace") }
  let!(:tax_profile_prop2) do
    create(
      :property_tax_profile,
      property: prop2,
      tax_year: 2025,
      schedule_e_property_type: "single_family_residence"
    )
  end

  before do
    Accounting::ChartOfAccounts.ensure_for(user.default_entity)

    unit = create(:rentable_unit, property: prop2)
    tenancy = create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2025, 1, 1))
    create(:rent_term, tenancy: tenancy, amount_cents: 200_000, effective_from: Date.new(2025, 1, 1))
    party = create(:party, entity: user.default_entity)
    create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant")

    Receipts::CreateService.call(
      tenancy: tenancy,
      payer_party: party,
      amount_cents: 200_000,
      received_on: Date.new(2025, 6, 1),
      payment_method: "check"
    )

    visit new_session_path
    fill_in "email", with: user.email
    fill_in "password", with: "password"
    click_on "Sign in"
    expect(page).to have_button("Sign out")
  end

  it "displays schedule E readiness across properties and navigates to setup and schedule E views", :js do
    visit reports_path(year: 2025)

    expect(page).to have_text("Reports")

    # Work first: the needs-work group holds the unconfigured property and the
    # ready group, below it, holds the one that is done.
    within("section[aria-labelledby='reports-work-heading']") do
      expect(page).to have_text("Needs work")
      expect(page).to have_text("123 Main St")
      expect(page).to have_text("Needs tax profile")
      expect(page).to have_link("Set up profile")
      expect(page).to have_no_text("742 Evergreen Terrace")
    end

    within("section[aria-labelledby='reports-ready-heading']") do
      expect(page).to have_text("Ready")
      expect(page).to have_text("742 Evergreen Terrace")
      expect(page).to have_text("$2,000.00")
      expect(page).to have_link("View")
      expect(page).to have_link("Download PDF")
      expect(page).to have_no_text("123 Main St")
    end

    # Click view on 742 Evergreen Terrace
    within("#property_#{prop2.id}_schedule_e_status") do
      click_on "View"
    end

    expect(page).to have_text("Schedule E, 2025")
    expect(page).to have_text("742 Evergreen Terrace")
    expect(page).to have_text("Rents received")
    expect(page).to have_text("$2,000.00")
  end

  after { resize_window_to(1400, 1400) }

  it "uses a primary confirmation for locking a tax year and a dismissible popover for reopening", :js do
    create(:property_tax_profile, property: prop1, tax_year: 2025, schedule_e_property_type: "single_family_residence")

    visit reports_path(year: 2025)
    expect(page).to have_css("#confirm-modal[data-connected='true']", visible: :all)

    # Lock tax year opens primary-toned confirmation with contextual label
    page.execute_script("document.querySelector('input[value=\"Lock tax year 2025\"]').click()")
    expect(page).to have_css("#confirm-modal[open]")
    confirm_btn = find("#confirm-modal [data-turbo-confirm-target='confirmButton']")
    expect(confirm_btn.text).to eq("Lock tax year 2025")
    expect(confirm_btn[:class]).to include("yn-btn-primary")
    expect(confirm_btn[:class]).not_to include("yn-btn-danger")

    # Confirm locking the tax year
    page.execute_script("document.querySelector('#confirm-modal [data-turbo-confirm-target=\"confirmButton\"]').click()")
    expect(page).to have_text("Tax year 2025 locked")

    # Reopen period opens as a floating popover menu dismissed by Escape
    page.execute_script("document.querySelector('details[data-controller=\"menu\"] > summary').click()")
    expect(page).to have_css("details[data-controller='menu'][open] .yn-menu")
    page.execute_script("document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))")
    expect(page).to have_no_css("details[data-controller='menu'][open]")

    # Reopen period stays inside a 375px phone viewport without horizontal page overflow
    resize_window_to(375, 667)
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= page.evaluate_script("document.documentElement.clientWidth")
    page.execute_script("document.querySelector('details[data-controller=\"menu\"] > summary').click()")
    expect(page).to have_css("details[data-controller='menu'][open] .yn-menu")
    wait_for_animation_frame
    left, right, width = page.evaluate_script(<<~JS)
      (() => {
        const rect = document.querySelector('details[data-controller="menu"] .yn-menu').getBoundingClientRect()
        return [Math.round(rect.left), Math.round(rect.right), document.documentElement.clientWidth]
      })()
    JS
    expect(left).to be >= 0
    expect(right).to be <= width
  end
end
