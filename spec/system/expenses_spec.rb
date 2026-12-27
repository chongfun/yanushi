require "rails_helper"

RSpec.describe "Expenses", type: :system do
  let!(:user) { create(:user) }
  let!(:property) { create(:property, entity: user.default_entity, address: "999 Expense Ave") }
  let!(:unit) { create(:rentable_unit, property: property) }
  let!(:party) { create(:party, entity: user.default_entity, display_name: "Tenant Party") }
  let!(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let!(:tenancy_party) { create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant") }

  before do
    visit new_session_path
    fill_in "email", with: user.email
    fill_in "password", with: "password"
    click_on "Sign in"
    expect(page).to have_button("Sign out")
  end

  it "creates an expense and adds tenant reimbursement charges" do
    visit expenses_path

    click_on "Record expense", match: :first

    select property.address, from: "Property"
    select "Repairs", from: "Category"
    fill_in "Paid on", with: Date.today.to_s
    fill_in "Amount", with: "450.00"
    fill_in "Vendor", with: "Roof Repair Pro"
    fill_in "Description", with: "Fixed the leaky roof"

    click_on "Record expense"

    expect(page).to have_text("Expense recorded")
    expect(page).to have_text("Repairs")
    expect(page).to have_text("Fixed the leaky roof")
    expect(page).to have_text("$450.00")
    expect(page).to have_text("Posted")

    expense = Expense.last

    # Add reimbursement charge
    click_on "Add reimbursement charge"
    select "#{unit.display_name} · #{party.display_name}", from: "Tenancy to charge"
    fill_in "Reimbursement amount", with: "150.00"
    fill_in "Description", with: "Roof repair tenant share"
    click_on "Post reimbursement charge"

    expect(page).to have_current_path(expense_path(expense))
    expect(page).to have_content("Reimbursement charge posted.")
    expect(page).to have_content("$150.00")
    expect(expense.reload.reimbursement_charges.count).to eq(1)
  end

  it "supports correcting and voiding an expense when no active reimbursements exist" do
    expense = create(:expense, :posted, property: property, amount_cents: 20_000, expense_kind: "utilities", description: "Water bill")

    visit expense_path(expense)

    # Correct expense (from the More menu)
    find("summary", text: "More").click
    click_on "Correct expense"
    expect(page).to have_content("reverses the original ledger entry")

    fill_in "expense[amount]", with: "250.00"
    fill_in "expense[description]", with: "Corrected water bill"
    click_on "Save correction"

    expect(page).to have_content("Expense corrected.")
    expect(page).to have_content("$250.00")
    expect(page).to have_content("Replacement Expense")

    # Visit the original superseded expense and verify audit trail
    visit expense_path(expense)
    expect(page).to have_content("Expense Corrected")
    expect(page).to have_content("Corrected (Superseded)")
    expect(page).not_to have_content("Expense Voided")
    replacement = expense.reload.superseded_by
    expect(page).to have_link("Expense ##{replacement.id}", href: expense_path(replacement))

    # Check index page shows Corrected badge
    visit expenses_path
    within("#expense_#{expense.id}") do
      expect(page).to have_content("Corrected")
    end

    # Void the replacement expense
    visit expense_path(replacement)
    find("summary", text: "More").click
    click_on "Void expense…"

    expect(page).to have_content("Expense voided and reversed.")
    expect(page).to have_content("Expense Voided")
    expect(page).to have_content("Voided & Reversed")
  end

  it "submits dynamically added split lines via PITI template and correction form", js: true do
    def set_field_value(element, value)
      page.execute_script(
        "arguments[0].value = arguments[1]; arguments[0].dispatchEvent(new Event('input', { bubbles: true })); arguments[0].dispatchEvent(new Event('change', { bubbles: true }))",
        element,
        value
      )
    end

    visit new_expense_path

    select property.address, from: "Property"
    check "Split this expense"
    click_on "Mortgage payment"

    set_field_value(find_field("Paid on"), Date.today.iso8601)
    set_field_value(find_field("Amount"), "2500.00")
    set_field_value(find_field("Vendor"), "Mortgage Lender")

    expect(page).to have_css("[data-split-line-row]", count: 3)
    rows = all("[data-split-line-row]")
    amounts = [ "800.00", "1200.00", "500.00" ]
    # Each row needs its own index, or Rails would merge two rows into one line.
    # The indexes start after the one used by the row that ticking the box
    # added, which the template replaced.
    indexes = rows.map { |row| row.find("input[data-split-role='amount']")[:name][/\[(\d+)\]\[amount\]\z/, 1] }
    expect(indexes.compact.uniq.size).to eq(3)
    rows.each_with_index do |row, idx|
      set_field_value(row.find("input[data-split-role='amount']"), amounts[idx])
    end

    click_on "Record expense"

    expect(page).to have_text("Expense recorded")
    created = Expense.last
    expect(created.split?).to be(true)
    expect(created.paid_on).to eq(Date.today)
    expect(created.expense_lines.count).to eq(3)
    expect(created.expense_lines.map(&:line_kind)).to eq(%w[mortgage_principal mortgage_interest escrow_funding])

    find("summary", text: "More").click
    click_on "Correct expense"
    expect(page).to have_content("reverses the original ledger entry")

    click_on "Add split line"
    expect(page).to have_css("[data-split-line-row]", count: 4)
    correction_rows = all("[data-split-line-row]")
    last_row = correction_rows.last
    expect(last_row.find("input[data-split-role='amount']")[:name]).to match(/\[3\]\[amount\]\z/)
    within(last_row) do
      select property.address, from: find("select[data-split-role='property']")[:name]
      select "Repairs", from: find("select[data-split-role='lineKind']")[:name]
    end
    set_field_value(last_row.find("input[data-split-role='amount']"), "100.00")
    set_field_value(last_row.find("input[data-split-role='memo']"), "Inspection fee")
    set_field_value(find_field("expense_amount"), "2600.00")
    expect(page).to have_content("Allocated $2,600.00")
    click_on "Save correction"

    expect(page).to have_content("Expense corrected.")
    replacement = created.reload.superseded_by
    expect(replacement.expense_lines.count).to eq(4)
    expect(replacement.amount_cents).to eq(260_000)
  end

  it "gives every split line field room to show its text", js: true do
    visit new_expense_path
    check "Split this expense"
    click_on "Mortgage payment"
    expect(page).to have_css("[data-split-line-row]", count: 3)

    # A closed list draws its arrow inside the box, so 20px of it holds no text.
    clipped = page.evaluate_script(<<~JS)
      (() => {
        const pen = document.createElement("canvas").getContext("2d")
        const room = (el) => {
          const style = getComputedStyle(el)
          pen.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`
          return el.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)
        }
        const found = []
        const shown = [...document.querySelectorAll("[data-split-line-row]")].filter((row) => row.offsetParent)
        shown.forEach((row, index) => {
          row.querySelectorAll("select").forEach((list) => {
            const space = room(list) - 20
            const longest = Math.max(...[...list.options].map((option) => pen.measureText(option.textContent).width))
            if (longest > space) found.push(`line ${index + 1} ${list.dataset.splitRole}: ${Math.round(longest)} in ${Math.round(space)}`)
          })
          const memo = row.querySelector("[data-split-role='memo']")
          const space = room(memo)
          const hint = pen.measureText(memo.placeholder).width
          if (hint > space) found.push(`line ${index + 1} memo: ${Math.round(hint)} in ${Math.round(space)}`)
        })
        return found
      })()
    JS
    expect(clipped).to eq([])

    expect(page).to have_css("[data-split-line-row] label", text: "Unit", exact_text: true, count: 3)
  end

  it "preserves the selected unit when enabling split mode on a unit-scoped expense correction", js: true do
    expense = Expenses::CreateService.call(
      property: property,
      rentable_unit: unit,
      expense_kind: "repairs",
      amount: "150.00",
      paid_on: Date.today,
      description: "Unit sink repair"
    ).value!.data[:expense]

    visit correction_expense_path(expense)
    expect(find_field("expense_rentable_unit_id").value).to eq(unit.id.to_s)

    find("input[data-expense-split-target='toggle']").click
    expect(page).to have_css("[data-split-line-row]", count: 1)

    row = find("[data-split-line-row]")
    expect(row.find("select[data-split-role='unit']").value).to eq(unit.id.to_s)

    click_on "Save correction"
    expect(page).to have_content("Expense corrected.")
    replacement = expense.reload.superseded_by
    expect(replacement.expense_lines.count).to eq(1)
    expect(replacement.expense_lines.first.rentable_unit_id).to eq(unit.id)
  end
end
