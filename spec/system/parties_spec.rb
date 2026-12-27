require "rails_helper"

RSpec.describe "Parties", type: :system do
  let!(:user) { create(:user) }

  before do
    visit new_session_path
    fill_in "email", with: user.email
    fill_in "password", with: "password"
    click_on "Sign in"
    expect(page).to have_button("Sign out")
  end

  it "creates a party successfully" do
    visit parties_path
    click_on "New party"

    fill_in "Legal or display name", with: "Jane Doe"
    select "Individual", from: "Party type"
    fill_in "Email", with: "jane@example.com"
    fill_in "Phone", with: "555-1234"

    click_on "Add party"

    expect(page).to have_text("Party created")
    expect(page).to have_text("Jane Doe")
  end

  it "filters parties by type automatically and searches by name", js: true do
    create(:party, entity: user.default_entity, display_name: "Alice Tenant", party_type: "individual")
    create(:party, entity: user.default_entity, display_name: "Acme Plumbing Co", party_type: "organization")

    visit parties_path
    expect(page).to have_text("Alice Tenant")
    expect(page).to have_text("Acme Plumbing Co")

    select "Organization", from: "pt-type"
    expect(page).to have_current_path(/party_type=organization/)
    expect(page).to have_text("Acme Plumbing Co")
    expect(page).to have_no_text("Alice Tenant")

    click_on "Clear filters"
    expect(page).to have_current_path(parties_path)
    expect(page).to have_text("Alice Tenant")
    fill_in "pt-search", with: "Alice"
    click_on "Apply"
    expect(page).to have_current_path(/search=Alice/)
    expect(page).to have_text("Alice Tenant")
    expect(page).to have_no_text("Acme Plumbing Co")
  end
end
