require 'rails_helper'

RSpec.describe "Sessions", type: :system do
  let!(:user) { create(:user) }

  it "shows a failed sign-in inside the form, not as a toast" do
    visit new_session_path

    fill_in "email", with: "wrong@example.com"
    fill_in "password", with: "wrongpassword"
    click_on "Sign in"

    expect(page).to have_css("form .yn-alert-danger[role='alert']", text: "Try another email address or password.")
    expect(page).to have_no_css("#flash-messages [role='alert']")
    expect(page).to have_field("email", with: "wrong@example.com")
  end

  it "redirects appropriately on successful login" do
    visit new_session_path

    fill_in "email", with: user.email
    fill_in "password", with: "password"
    click_on "Sign in"

    expect(page).to have_current_path(dashboard_path(entity_id: user.default_entity.id))
  end
end
