require "rails_helper"

RSpec.describe "Phone layout", type: :system, js: true do
  let!(:user) { create(:user) }
  let!(:property) { create(:property, entity: user.default_entity, address: "100 Elm Street") }
  let!(:unit) { create(:rentable_unit, property: property, name: "Unit A") }
  let!(:party) { create(:party, entity: user.default_entity, display_name: "Alex Smith") }
  let!(:tenancy) do
    create(:tenancy, :month_to_month, property: property, rentable_unit: unit,
      commencement_date: Date.current - 2.months)
  end
  let!(:tenancy_party) do
    create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant", effective_from: tenancy.commencement_date)
  end
  let!(:rent_term) do
    create(:rent_term, tenancy: tenancy, amount_cents: 245_000, effective_from: tenancy.commencement_date, due_day: 1)
  end

  before do
    Accounting::ChartOfAccounts.ensure_for(user.default_entity)
    visit new_session_path
    fill_in "email", with: user.email
    fill_in "password", with: "password"
    click_on "Sign in"
    expect(page).to have_current_path(dashboard_path)
  end

  after { resize_window_to(1400, 1400) }

  # Headless Chrome can drop a real click under phone emulation, so the menu
  # opens through a scripted click on its summary.
  def open_more_menu
    page.execute_script("document.querySelector('details[data-controller=\"menu\"] > summary').click()")
    expect(page).to have_css("details[data-controller='menu'][open]")
    wait_for_animation_frame
  end

  def menu_edges
    page.evaluate_script(<<~JS)
      (() => {
        const rect = document.querySelector('details[data-controller="menu"] .yn-menu').getBoundingClientRect()
        return [Math.round(rect.left), Math.round(rect.right), document.documentElement.clientWidth]
      })()
    JS
  end

  def heights_of(selector)
    page.evaluate_script(<<~JS)
      [...document.querySelectorAll(#{selector.to_json})]
        .map(el => el.getBoundingClientRect())
        .filter(rect => rect.width > 0)
        .map(rect => Math.round(rect.height))
    JS
  end

  it "keeps the More menu on the screen when the page actions wrap under the title" do
    resize_window_to(375, 667)
    visit tenancy_path(tenancy)
    expect(page).to have_css("h1")

    open_more_menu

    left, right, width = menu_edges
    expect(left).to be >= 0
    expect(right).to be <= width
    expect(page).to have_link("Edit agreement")
  end

  it "leaves the More menu hanging from the right edge of its button on a wide screen" do
    visit tenancy_path(tenancy)
    expect(page).to have_css("h1")

    open_more_menu

    left, right, width = menu_edges
    expect(left).to be >= 0
    expect(right).to be <= width
    expect(page).to have_no_css(".yn-menu[data-align]")
  end

  it "sets field text at 16px so iOS Safari does not zoom the page on focus" do
    resize_window_to(375, 667)
    visit new_receipt_path
    expect(page).to have_css("h1", text: "Record receipt")

    sizes = page.evaluate_script(<<~JS)
      [...document.querySelectorAll("main .yn-input, main .yn-select, main .yn-textarea")]
        .filter(el => el.getBoundingClientRect().width > 0)
        .map(el => parseFloat(getComputedStyle(el).fontSize))
    JS

    expect(sizes).not_to be_empty
    expect(sizes).to all(be >= 16)
  end

  it "gives breadcrumb steps, top bar links and row actions a 24px tap height" do
    resize_window_to(375, 667)
    visit tenancy_agreement_path(tenancy)
    expect(page).to have_text("Participants")

    breadcrumbs = heights_of(".yn-eyebrow a")
    top_bar = heights_of("header.lg\\:hidden a")
    row_actions = heights_of("main .yn-tap")

    expect(breadcrumbs).not_to be_empty
    expect(top_bar).not_to be_empty
    expect(row_actions).not_to be_empty
    expect(breadcrumbs + top_bar + row_actions).to all(be >= 24)
  end

  # Returns the contrast of each matching element against what is behind it.
  # The property names which of the element's colors to measure.
  def contrast_ratios(selector, property)
    page.evaluate_script(<<~JS, selector, property)
      ((selector, property) => {
        const canvas = document.createElement("canvas")
        canvas.width = canvas.height = 1
        const context = canvas.getContext("2d", { willReadFrequently: true })
        const pixel = color => {
          context.clearRect(0, 0, 1, 1)
          context.fillStyle = color
          context.fillRect(0, 0, 1, 1)
          return [...context.getImageData(0, 0, 1, 1).data]
        }
        const luminance = color => {
          const [r, g, b] = pixel(color).slice(0, 3).map(value => {
            const channel = value / 255
            return channel <= 0.03928 ? channel / 12.92 : Math.pow((channel + 0.055) / 1.055, 2.4)
          })
          return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        const backdrop = el => {
          for (let node = el.parentElement; node; node = node.parentElement) {
            const color = getComputedStyle(node).backgroundColor
            if (pixel(color)[3] === 255) return color
          }
          return "#ffffff"
        }
        return [...document.querySelectorAll(selector)]
          .filter(el => el.getBoundingClientRect().width > 0)
          .map(el => {
            const front = luminance(getComputedStyle(el)[property])
            const back = luminance(backdrop(el))
            return (Math.max(front, back) + 0.05) / (Math.min(front, back) + 0.05)
          })
      })(arguments[0], arguments[1])
    JS
  end

  it "outlines fields with at least 3 to 1 contrast against the page" do
    visit new_receipt_path
    expect(page).to have_css("h1", text: "Record receipt")

    ratios = contrast_ratios("main .yn-input, main .yn-select, main .yn-textarea", "borderTopColor")

    expect(ratios).not_to be_empty
    expect(ratios).to all(be >= 3.0)
  end

  it "outlines secondary buttons with at least 3 to 1 contrast against the page" do
    visit property_path(property)
    expect(page).to have_css("h1", text: "100 Elm Street")

    ratios = contrast_ratios(".yn-btn-secondary", "borderTopColor")

    expect(ratios).not_to be_empty
    expect(ratios).to all(be >= 3.0)
  end

  it "shows warning and neutral status dots at 3 to 1 or more" do
    create(:rentable_unit, property: property, name: "Unit B")
    visit property_path(property)
    expect(page).to have_css(".yn-dot-warn")
    expect(page).to have_css(".yn-status", text: "Vacant")

    ratios = contrast_ratios(".yn-dot", "backgroundColor")

    expect(ratios.size).to be >= 2
    expect(ratios).to all(be >= 3.0)
  end

  it "shows secondary text at 7 to 1 or more against the page" do
    visit new_receipt_path
    expect(page).to have_css("h1", text: "Record receipt")

    ratios = contrast_ratios("main .yn-eyebrow, main .yn-optional, main p.text-stone-600", "color")

    expect(ratios.size).to be >= 3
    expect(ratios).to all(be >= 7.0)
  end

  it "hides the slash between breadcrumb steps from screen readers" do
    visit new_receipt_path
    expect(page).to have_css("h1", text: "Record receipt")

    expect(page).to have_css(".yn-eyebrow .yn-crumb-sep[aria-hidden='true']", text: "/", visible: :all)
    expect(contrast_ratios(".yn-crumb-sep", "color")).to all(be >= 4.5)
  end

  it "gives the mobile drawer close button a 44px target and wraps the entities header on 375px" do
    resize_window_to(375, 667)
    visit dashboard_path
    page.execute_script("document.querySelector('header.lg\\\\:hidden button[aria-label=\"Open navigation\"]').click()")
    expect(page).to have_css("#navigation-drawer[open]")

    close_height = page.evaluate_script(
      "Math.round(document.querySelector('#navigation-drawer button[aria-label=\"Close navigation\"]').getBoundingClientRect().height)"
    )
    expect(close_height).to be >= 44

    visit entities_path
    expect(page).to have_css("h1", text: "Entities")
    expect(page).to have_link("New entity")
    overflow = page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
    expect(overflow).to be <= 0
  end
end
