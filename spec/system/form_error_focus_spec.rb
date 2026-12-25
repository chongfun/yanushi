require "rails_helper"

# Where keyboard focus lands when a form comes back with errors.
RSpec.describe "Form error focus", type: :system, js: true do
  let!(:user) { create(:user) }
  let!(:property) { create(:property, entity: user.default_entity, address: "12 Focus Lane") }
  let!(:unit) { create(:rentable_unit, property: property) }

  def sign_in
    visit new_session_path
    fill_in "email", with: user.email
    fill_in "password", with: "password"
    click_on "Sign in"
    expect(page).to have_button("Sign out")
  end

  def focused(attribute)
    page.evaluate_script("document.activeElement.getAttribute(#{attribute.to_json})")
  end

  it "moves focus to the message after a failed sign-in" do
    visit new_session_path
    fill_in "email", with: user.email
    fill_in "password", with: "not the password"
    click_on "Sign in"

    expect(page).to have_css("form [role='alert']", text: "Try another email address or password.")
    wait_for_animation_frame
    expect(focused("role")).to eq("alert")
  end

  it "starts a tenant invitation on the password field and moves focus to the message when it fails" do
    party = create(:party, entity: user.default_entity, email_address: "tenant@example.com")
    create(:tenancy_party, tenancy: create(:tenancy, rentable_unit: unit), party: party, role: "tenant")
    token = TenantPortal::InviteService.call(party: party, entity: user.default_entity, invited_by: user).value!.data[:raw_token]

    visit tenant_invitation_path(token: token)
    expect(page).to have_css("h1", text: "12 Focus Lane")
    expect(focused("id")).to eq("invite-password")

    fill_in "Password", with: "long-password"
    fill_in "Confirm password", with: "different-password"
    click_on "Create account & accept invitation"

    expect(page).to have_css("form [role='alert']", text: "Passwords did not match.")
    expect(page).to have_no_css("#flash-messages [role='alert']")
    wait_for_animation_frame
    expect(focused("role")).to eq("alert")
    expect(page).to have_css("#invite-password-confirmation[aria-invalid='true']")
  end

  it "moves focus to the summary of a page form, and marks the field" do
    sign_in
    visit new_opening_balance_path
    select "Cash", from: "Account", match: :first
    fill_in "Cutover date", with: Date.new(2026, 1, 1)
    fill_in "Amount", with: "0"
    click_on "Post opening balance"

    expect(page).to have_css("form [role='alert']", text: "Opening balance couldn't be posted. 1 field needs a fix.")
    wait_for_animation_frame
    expect(focused("role")).to eq("alert")
    expect(focused("data-controller")).to eq("form-errors")

    expect(page).to have_css("#opening_balance_amount[aria-invalid='true']")
    expect(page).to have_css("#opening_balance_amount-error", text: "Amount must be greater than $0.00")
    expect(page).to have_no_css("#flash-messages [role='alert']")
  end

  it "moves focus to the first failed field of a dialog form, away from the field that had it" do
    sign_in
    visit property_path(property)
    click_on "Record expense", match: :first
    expect(page).to have_css("dialog#modal[open] #expense-form")

    # The dialog starts on the form's first control, not on its close button.
    wait_for_animation_frame
    expect(focused("id")).to eq("expense-unit")

    select "Repairs", from: "Category"
    fill_in "Amount", with: "0"
    fill_in "Description", with: "Gutter repair"
    # Turbo puts focus back on a field with an id after it swaps the form, so
    # the submit starts from one that is not the failed field.
    page.execute_script("document.getElementById('expense-desc').focus(); document.getElementById('expense-form').requestSubmit()")

    expect(page).to have_css("dialog#modal[open] [role='alert']", text: "Expense couldn't be recorded")
    expect(page).to have_css("#expense-amount[aria-invalid='true']")
    wait_for_animation_frame
    expect(focused("id")).to eq("expense-amount")
  end
end
