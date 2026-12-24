require "rails_helper"

RSpec.describe "README screenshots", type: :system, js: true do
  def shot(name)
    wait_for_animation_frame
    sleep 0.6
    File.binwrite(Rails.root.join("tmp/shots/#{name}.png"), Base64.decode64(page.driver.browser.screenshot_as(:base64)))
  end

  def size(width, height)
    browser = page.driver.browser
    browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: height, deviceScaleFactor: 1, mobile: width < 500)
    browser.execute_cdp("Emulation.setScrollbarsHidden", hidden: true)
  end

  it "captures the dialogs" do
    FileUtils.mkdir_p(Rails.root.join("tmp/shots"))
    load Rails.root.join("db/seeds.rb")
    seeded = User.find_by!(email: "me@kylechong.com")
    seeded.update!(email: "owner@example.com")
    entity = seeded.default_entity
    size(1280, 800)

    visit new_session_path
    fill_in "email", with: "owner@example.com"
    fill_in "password", with: "password123"
    click_on "Sign in"
    expect(page).to have_css("h1", text: "Overview")

    eid = { entity_id: entity.id }
    homer = entity.parties.find_by!(display_name: "Homer Simpson").tenancies.first
    receipt = Receipt.where(tenancy: homer).first

    [ [ 1280, 800, "" ], [ 375, 667, "_phone" ] ].each do |width, height, suffix|
      size(width, height)
      visit tenancy_path(homer, eid)
      expect(page).to have_css("#tenancy_activity")
      click_on "Record receipt"
      expect(page).to have_css("dialog[open] form")
      shot "record_receipt_dialog#{suffix}"

      visit receipt_path(receipt, eid)
      expect(page).to have_css("#confirm-modal[data-connected='true']", visible: :all)
      page.execute_script("document.querySelector('button[data-turbo-confirm]').click()")
      expect(page).to have_css("#confirm-modal[open]")
      shot "confirm#{suffix}"
    end

    visit tenancy_path(homer, eid)
    find("button[aria-label='Open navigation']").click
    expect(page).to have_css("#navigation-drawer[open]")
    shot "drawer_phone"
    puts "DRAWER #{page.evaluate_script("JSON.stringify(document.querySelector('#navigation-drawer').getBoundingClientRect())")}"
  end
end
