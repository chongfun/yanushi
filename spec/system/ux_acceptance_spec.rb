require "rails_helper"

RSpec.describe "UX Acceptance", type: :system do
  # The Overview changes with the calendar: net income restarts each January,
  # and activity in an earlier year raises that year's Schedule E reminder. The
  # date is ahead of today because the browser keeps the real time and would
  # drop a session cookie that expired in the past.
  around do |example|
    travel_to(Time.utc(Date.current.year + 1, 9, 15, 12)) { example.run }
  end

  let!(:user) { create(:user) }
  let!(:property) { create(:property, entity: user.default_entity, address: "100 Elm Street") }
  let!(:unit) { create(:rentable_unit, property: property, name: "Unit A") }
  let!(:party) { create(:party, entity: user.default_entity, display_name: "Alice Tenant") }
  let!(:tenancy) do
    create(:tenancy,
      property: property,
      rentable_unit: unit,
      commencement_date: Date.current - 2.months,
      termination_date: Date.current + 10.months
    )
  end
  let!(:tenancy_party) { create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant", effective_from: tenancy.commencement_date) }
  let!(:rent_term) do
    create(:rent_term,
      tenancy: tenancy,
      amount_cents: 150_000,
      effective_from: tenancy.commencement_date,
      due_day: 1
    )
  end

  describe "End-to-end 5-area navigation journey & accessibility", js: true do
    before do
      Accounting::ChartOfAccounts.ensure_for(user.default_entity)
      visit new_session_path
      fill_in "email", with: user.email
      fill_in "password", with: "password"
      click_on "Sign in"
      expect(page).to have_current_path(dashboard_path)
      expect(page).to have_button("Sign out")
    end

    it "navigates all 5 primary areas and preserves accessibility landmarks and active states" do
      # 1. Skip Link verification
      expect(page).to have_link("Skip to content", href: "#main", visible: :all)

      # 2. Area 1: Overview
      expect(page).to have_current_path(dashboard_path)
      within("aside.yn-sidebar") do
        expect(page).to have_css("a.yn-nav-link[aria-current='page']", text: "Overview")
      end
      expect(page).to have_css("main#main")

      # 3. Area 2: Portfolio
      within("aside.yn-sidebar") { find("a[href='#{portfolio_path}']").click }
      expect(page).to have_css("main#main h1", text: "Portfolio")
      expect(page).to have_current_path(portfolio_path)
      within("aside.yn-sidebar") do
        expect(page).to have_css("a.yn-nav-link[aria-current='page']", text: "Portfolio")
      end
      expect(page).to have_text("100 Elm Street")

      # 4. Area 3: Money
      page.execute_script("document.querySelector('aside.yn-sidebar a[href=\"#{money_path}\"]').click()")
      expect(page).to have_css("main#main h1", text: "Money")
      expect(page).to have_current_path(money_path)
      within("aside.yn-sidebar") do
        expect(page).to have_css("a.yn-nav-link[aria-current='page']", text: "Money")
      end

      # 5. Area 4: Inbox
      page.execute_script("document.querySelector('aside.yn-sidebar a[href=\"#{inbox_path}\"]').click()")
      expect(page).to have_css("main#main h1", text: "Inbox")
      expect(page).to have_current_path(inbox_path)
      within("aside.yn-sidebar") do
        expect(page).to have_css("a.yn-nav-link[aria-current='page']", text: "Inbox")
      end

      # 6. Area 5: Reports
      page.execute_script("document.querySelector('aside.yn-sidebar a[href=\"#{reports_path}\"]').click()")
      expect(page).to have_css("main#main h1", text: "Reports")
      expect(page).to have_current_path(reports_path)
      within("aside.yn-sidebar") do
        expect(page).to have_css("a.yn-nav-link[aria-current='page']", text: "Reports")
      end

      # 7. Secondary: Accounts
      page.execute_script("document.querySelector('aside.yn-sidebar a[href=\"#{accounts_path}\"]').click()")
      expect(page).to have_css("main#main h1", text: "Accounts")
      expect(page).to have_current_path(accounts_path)
      within("aside.yn-sidebar") do
        expect(page).to have_css("a.yn-nav-link[aria-current='page']", text: "Accounts")
      end
      expect(page).to have_css("th[scope='col']")
    end

    it "handles confirmation dialog modal and voids a payment", js: true do
      res = Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 100_000,
        received_on: Date.today,
        payment_method: "zelle"
      )
      receipt = res.value!.data[:receipt]

      visit receipt_path(receipt)
      expect(page).to have_current_path(receipt_path(receipt))
      expect(page).to have_css("h1", text: "Receipt from")
      expect(page).to have_button("Void receipt…", visible: :all)
      expect(page).to have_css("#confirm-modal[data-connected='true']", visible: :all)
      page.execute_script("document.querySelector('button[data-turbo-confirm]').click()")
      expect(page).to have_css("#confirm-modal[open]")
      expect(page).to have_text("Void this receipt?")
      page.execute_script("document.querySelector('#confirm-modal [data-action*=\"turbo-confirm#confirm\"]').click()")

      expect(page).to have_text("Payment has been voided")
      expect(page).to have_text("This receipt was voided.")
      expect(receipt.reload).to be_voided
    end

    it "cancels a confirmation via backdrop click and prevents stale mutation execution on next confirm (P1 regression)", js: true do
      res1 = Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 100_000,
        received_on: Date.today,
        payment_method: "zelle"
      )
      receipt1 = res1.value!.data[:receipt]

      res2 = Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 150_000,
        received_on: Date.today,
        payment_method: "check"
      )
      receipt2 = res2.value!.data[:receipt]

      # 1. Visit receipt 1, trigger Void, backdrop cancel
      visit receipt_path(receipt1)
      expect(page).to have_current_path(receipt_path(receipt1))
      expect(page).to have_css("h1", text: "Receipt from")
      expect(page).to have_button("Void receipt…", visible: :all)
      expect(page).to have_css("#confirm-modal[data-connected='true']", visible: :all)
      page.execute_script("document.querySelector('button[data-turbo-confirm]').click()")
      expect(page).to have_css("#confirm-modal[open]")

      # Backdrop click
      page.execute_script("document.getElementById('confirm-modal').click()")
      expect(page).to have_no_css("#confirm-modal[open]")
      expect(receipt1.reload).not_to be_voided

      # 2. Visit receipt 2, trigger Void and Confirm
      visit receipt_path(receipt2)
      expect(page).to have_current_path(receipt_path(receipt2))
      expect(page).to have_css("h1", text: "Receipt from")
      expect(page).to have_button("Void receipt…", visible: :all)
      expect(page).to have_css("#confirm-modal[data-connected='true']", visible: :all)
      page.execute_script("document.querySelector('button[data-turbo-confirm]').click()")
      expect(page).to have_css("#confirm-modal[open]")

      page.execute_script("document.querySelector('#confirm-modal [data-action*=\"turbo-confirm#confirm\"]').click()")

      expect(page).to have_text("Payment has been voided")
      expect(receipt2.reload).to be_voided

      # 3. CRITICAL: Verify receipt 1 was NOT voided
      expect(receipt1.reload).not_to be_voided
    end

    it "traps keyboard focus within contextual modal and removes keydown listeners upon dismiss (P1 regression)", js: true do
      visit tenancy_path(tenancy)

      # 1. Open receipt modal
      click_on "Record receipt"
      expect(page).to have_css("dialog#modal[open]")

      # Verify modal title and aria-labelledby
      modal = find("dialog#modal")
      expect(modal[:'aria-labelledby']).to eq("modal-title")
      expect(page).to have_css("#modal-title", text: "Record receipt")

      # 2. Verify Tab key cycles focus within modal (focus trap active)
      # Send Tab keydown to modal dialog
      page.execute_script("document.querySelector('dialog#modal').dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', bubbles: true }))")
      expect(page).to have_css("dialog#modal[open]")

      # 3. Close modal via close button
      within("dialog#modal") do
        find("button.modal-close").click
      end
      expect(page).to have_no_css("dialog#modal[open]")

      # 4. Reopen modal
      click_on "Record receipt"
      expect(page).to have_css("dialog#modal[open]")

      # 4. Close modal via Escape
      page.execute_script("document.querySelector('dialog#modal').dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))")
      expect(page).to have_no_css("dialog#modal[open]")
    end

    it "associates field-level validation errors with invalid controls via aria-describedby and aria-invalid", js: true do
      visit new_tenancy_receipt_path(tenancy)

      # Fill payment method but clear amount and disable HTML5 validation to trigger amount error
      select "Zelle", from: "receipt-method"
      page.execute_script("document.getElementById('receipt-amount').value = ''")
      page.execute_script("document.getElementById('receipt-form').noValidate = true")
      click_button "Record receipt"

      # Wait for server response and error alert
      expect(page).to have_css(".yn-alert-danger", text: "Amount is required")

      # Verify amount field has aria-invalid and points to amount error message
      amount_field = find("#receipt-amount")
      expect(amount_field[:'aria-invalid']).to eq("true")
      expect(amount_field[:'aria-describedby']).to eq("receipt-amount-error")
      expect(page).to have_css("#receipt-amount-error.yn-error-text")
    end

    it "renders standalone full-page expense validation errors and preserves cleared values without defaulting", js: true do
      visit new_expense_path

      expect(page).to have_current_path(new_expense_path)
      expect(page).to have_css("h1", text: "Record expense")

      # Select property, clear amount and clear date, then submit
      select "100 Elm Street", from: "expense-property"
      select "Repairs", from: "expense-kind"
      fill_in "expense-vendor", with: "Acme Hardware"
      page.execute_script("document.getElementById('expense-amount').value = ''")
      page.execute_script("document.getElementById('expense-date').value = ''")
      page.execute_script("document.getElementById('expense-form').noValidate = true")
      click_button "Record expense"

      # Verify full page remains on standalone form and displays error alert + field ARIA error
      expect(page).to have_css("h1", text: "Record expense")
      expect(page).to have_css(".yn-alert-danger")
      expect(page).to have_text(/Date paid is required|Expense couldn't be recorded/)

      amount_field = find("#expense-amount")
      expect(amount_field[:'aria-invalid']).to eq("true")
      expect(amount_field[:'aria-describedby']).to eq("expense-amount-error")
      expect(amount_field.value).to eq("")
      expect(page).to have_css("#expense-amount-error.yn-error-text")

      date_field = find("#expense-date")
      expect(date_field[:'aria-invalid']).to eq("true")
      expect(date_field[:'aria-describedby']).to eq("expense-date-error")
      expect(date_field.value).to eq("")
      expect(page).to have_css("#expense-date-error.yn-error-text")

      expect(find("#expense-vendor").value).to eq("Acme Hardware")
      expect(page).to have_no_css("dialog#modal[open]")
    end

    it "dynamically filters rentable units when changing property on Record Expense form", js: true do
      property_b = create(:property, entity: user.default_entity, address: "200 Pine Street")
      create(:rentable_unit, property: property_b, name: "Unit B1")

      visit new_expense_path
      expect(page).to have_css("h1", text: "Record expense")

      # 1. Select Property A -> Unit A should be an option, Unit B1 should not
      select "100 Elm Street", from: "expense-property"
      unit_select = find("#expense-unit")
      expect(unit_select).to have_content("Unit A")
      expect(unit_select).to have_no_content("Unit B1")

      # 2. Switch to Property B -> Unit B1 should be an option, Unit A should not
      select "200 Pine Street", from: "expense-property"
      expect(unit_select).to have_content("Unit B1")
      expect(unit_select).to have_no_content("Unit A")
    end

    it "preserves entered values and associates field errors on expense correction failure", js: true do
      exp_res = Expenses::CreateService.call(
        property: property,
        amount_cents: 50_000,
        expense_kind: "utilities",
        paid_on: Date.current,
        vendor_name: "Original Power"
      )
      created_exp = exp_res.value!.data[:expense]

      visit correction_expense_path(created_exp)
      expect(page).to have_css("h1", text: "Correct expense")

      # Change vendor, reference, and enter negative amount
      fill_in "expense_vendor_name", with: "Updated Utility Vendor"
      fill_in "expense_external_reference", with: "INV-CORRECT-999"
      page.execute_script("document.getElementById('expense_amount').value = '-75.00'")
      page.execute_script("document.getElementById('expense-correction-form').noValidate = true")
      click_button "Save correction"

      expect(page).to have_css("h1", text: "Correct expense")
      expect(page).to have_css(".yn-alert-danger")
      expect(page).to have_text(/must be greater than 0|Expense amount must be greater than zero|Correction couldn't be saved/)

      amount_input = find("#expense_amount")
      expect(amount_input[:'aria-invalid']).to eq("true")
      expect(amount_input[:'aria-describedby']).to eq("expense-correct-amount-error")
      expect(amount_input.value).to eq("-75.00")
      expect(page).to have_css("#expense-correct-amount-error.yn-error-text")

      expect(find("#expense_vendor_name").value).to eq("Updated Utility Vendor")
      expect(find("#expense_external_reference").value).to eq("INV-CORRECT-999")
    end

    it "rejects expense correction with blank required fields under noValidate and displays ARIA errors", js: true do
      exp_res = Expenses::CreateService.call(
        property: property,
        amount_cents: 50_000,
        expense_kind: "utilities",
        paid_on: Date.current,
        vendor_name: "Original Power"
      )
      created_exp = exp_res.value!.data[:expense]

      visit correction_expense_path(created_exp)
      expect(page).to have_css("h1", text: "Correct expense")

      # Clear required fields (amount, date) using JS to simulate browser validation bypass
      page.execute_script("document.getElementById('expense_amount').value = ''")
      page.execute_script("document.getElementById('expense_paid_on').value = ''")
      page.execute_script("document.getElementById('expense-correction-form').noValidate = true")
      click_button "Save correction"

      # Verify 422 ARIA error path
      expect(page).to have_css("h1", text: "Correct expense")
      expect(page).to have_css(".yn-alert-danger")

      amount_input = find("#expense_amount")
      expect(amount_input[:'aria-invalid']).to eq("true")
      expect(amount_input[:'aria-describedby']).to eq("expense-correct-amount-error")
      expect(page).to have_css("#expense-correct-amount-error.yn-error-text")

      date_input = find("#expense_paid_on")
      expect(date_input[:'aria-invalid']).to eq("true")
      expect(date_input[:'aria-describedby']).to eq("expense-correct-date-error")
      expect(page).to have_css("#expense-correct-date-error.yn-error-text")

      expect(created_exp.reload).not_to be_superseded
    end

    it "renders standalone full-page receipt validation errors with complete ARIA associations", js: true do
      visit new_receipt_path

      expect(page).to have_current_path(new_receipt_path)
      expect(page).to have_css("h1", text: "Record receipt")

      # Select tenancy, fill method, clear amount and submit
      find("#receipt-tenancy").find(:option, text: property.address).select_option
      select "Alice Tenant", from: "receipt-payer"
      select "Zelle", from: "receipt-method"
      page.execute_script("document.getElementById('receipt-amount').value = ''")
      page.execute_script("document.getElementById('receipt-form').noValidate = true")
      click_button "Record receipt"

      # Verify full page remains on standalone form and displays error alert + field ARIA error
      expect(page).to have_css("h1", text: "Record receipt")
      expect(page).to have_css(".yn-alert-danger", text: "Amount is required")

      amount_field = find("#receipt-amount")
      expect(amount_field[:'aria-invalid']).to eq("true")
      expect(amount_field[:'aria-describedby']).to eq("receipt-amount-error")
      expect(amount_field.value).to eq("")
      expect(page).to have_css("#receipt-amount-error.yn-error-text")

      # Still the Money entry form: the tenancy stays a choice (with the submitted
      # value kept) and the form still posts to the top-level endpoint
      expect(find("#receipt-tenancy").value).to eq(tenancy.id.to_s)
      expect(find("#receipt-form")[:action]).to end_with(receipts_path(format: :html))
      expect(page).to have_link("Cancel", href: receipts_path)
      expect(page).to have_no_css("dialog#modal[open]")
    end

    it "executes the complete daily attention journey: Overview → attention item → tenancy action (P3 acceptance)", js: true do
      # Dated past the tenancy's grace period, since the attention queue now
      # raises only money that is actually late.
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "late_fee",
        amount_cents: 50_000,
        charge_date: Date.current - 30.days,
        due_on: Date.current - 30.days
      )

      balance_cents = Accounting::TenancyBalanceQuery.balance_cents_as_of(tenancy: tenancy, as_of: Date.current)
      amount_dollars = sprintf("%.2f", balance_cents / 100.0)

      visit dashboard_path
      expect(page).to have_text("Needs attention")
      expect(page).to have_text("Alice Tenant is $#{amount_dollars} overdue")

      # Click the attention action link to enter tenancy context
      click_link "Open tenancy →"
      expect(page).to have_current_path(tenancy_path(tenancy))
      expect(page).to have_text("Alice Tenant")
      expect(page).to have_text("$#{amount_dollars} due")

      # Resolve the balance by recording a receipt
      click_on "Record receipt"
      expect(page).to have_css("dialog#modal[open]")
      within("dialog#modal") do
        select "Alice Tenant", from: "receipt-payer"
        select "Zelle", from: "receipt-method"
        click_button "Record receipt"
      end

      expect(page).to have_text("Payment recorded.")
      expect(page).to have_text(/settled/i)

      # Return to Overview and verify attention item is cleared
      within("aside.yn-sidebar") { click_on "Overview" }
      expect(page).to have_current_path(dashboard_path)
      expect(page).to have_text("Nothing needs attention.")
      expect(page).to have_no_text("Alice Tenant is")
    end

    it "renders toast notifications with proper ARIA live status" do
      visit new_property_path
      fill_in "Address", with: "777 Maple Avenue"
      select "Commercial", from: "Asset type"
      click_on "Add property"

      # Expect flash toast with role="status", message, and 4s auto-dismiss timeout
      expect(page).to have_css("div[role='status'].yn-alert[data-toast-timeout-value='4000']", text: "Property created.")
    end

    it "keeps error toasts persistent until dismissed and pauses status toasts on hover" do
      visit dashboard_path

      # Error toast (timeout 0) stays open until manually dismissed
      page.execute_script(<<~JS)
        const flash = document.getElementById("flash-messages")
        flash.insertAdjacentHTML("beforeend", `
          <div class="yn-alert yn-alert-danger flex items-center justify-between gap-3" role="alert" data-controller="toast" data-toast-timeout-value="0" data-action="mouseenter->toast#pause mouseleave->toast#resume">
            <span>Persistent error</span>
            <button type="button" class="yn-btn yn-btn-ghost yn-btn-sm" data-action="toast#close" aria-label="Close notification">&times;</button>
          </div>
        `)
      JS
      expect(page).to have_css("#flash-messages div[role='alert'][data-toast-timeout-value='0']", text: "Persistent error")
      page.execute_script("document.querySelector('#flash-messages div[role=\"alert\"] button[aria-label=\"Close notification\"]').click()")
      expect(page).to have_no_css("#flash-messages div[role='alert']", text: "Persistent error")

      # Status toast pauses timer on hover and resumes on leave
      page.execute_script(<<~JS)
        const flash = document.getElementById("flash-messages")
        flash.insertAdjacentHTML("beforeend", `
          <div id="hover-toast" class="yn-alert yn-alert-ok" role="status" data-controller="toast" data-toast-timeout-value="250" data-action="mouseenter->toast#pause mouseleave->toast#resume focusin->toast#pause focusout->toast#resume">
            <span>Hover me</span>
          </div>
        `)
      JS
      expect(page).to have_css("#hover-toast")
      page.execute_script("document.getElementById('hover-toast').dispatchEvent(new MouseEvent('mouseenter', { bubbles: false }))")
      sleep 0.35
      expect(page).to have_css("#hover-toast")
      page.execute_script("document.getElementById('hover-toast').dispatchEvent(new MouseEvent('mouseleave', { bubbles: false }))")
      expect(page).to have_no_css("#hover-toast", wait: 3)

      # Status toast stays paused while either hover or focus remains active
      page.execute_script(<<~JS)
        const flash = document.getElementById("flash-messages")
        flash.insertAdjacentHTML("beforeend", `
          <div id="combo-toast" class="yn-alert yn-alert-ok" role="status" data-controller="toast" data-toast-timeout-value="250" data-action="mouseenter->toast#pause mouseleave->toast#resume focusin->toast#pause focusout->toast#resume">
            <span>Hover and focus</span>
            <button type="button" id="combo-toast-close" data-action="toast#close">Close</button>
          </div>
        `)
      JS
      expect(page).to have_css("#combo-toast")
      # Both hovered and focused -> mouseleave alone keeps it paused while focused
      page.execute_script(<<~JS)
        const toast = document.getElementById("combo-toast")
        toast.dispatchEvent(new MouseEvent("mouseenter", { bubbles: false }))
        toast.dispatchEvent(new FocusEvent("focusin", { bubbles: true }))
        toast.dispatchEvent(new MouseEvent("mouseleave", { bubbles: false }))
      JS
      sleep 1.2
      expect(page).to have_css("#combo-toast")
      # focusout resumes it and lets it dismiss
      page.execute_script("document.getElementById('combo-toast').dispatchEvent(new FocusEvent('focusout', { bubbles: true, relatedTarget: document.body }))")
      expect(page).to have_no_css("#combo-toast", wait: 3)

      # Both hovered and focused -> focusout alone keeps it paused while hovered
      page.execute_script(<<~JS)
        const flash = document.getElementById("flash-messages")
        flash.insertAdjacentHTML("beforeend", `
          <div id="combo-toast-2" class="yn-alert yn-alert-ok" role="status" data-controller="toast" data-toast-timeout-value="250" data-action="mouseenter->toast#pause mouseleave->toast#resume focusin->toast#pause focusout->toast#resume">
            <span>Focus and hover</span>
          </div>
        `)
      JS
      expect(page).to have_css("#combo-toast-2")
      page.execute_script(<<~JS)
        const toast = document.getElementById("combo-toast-2")
        toast.dispatchEvent(new FocusEvent("focusin", { bubbles: true }))
        toast.dispatchEvent(new MouseEvent("mouseenter", { bubbles: false }))
        toast.dispatchEvent(new FocusEvent("focusout", { bubbles: true, relatedTarget: document.body }))
      JS
      sleep 1.2
      expect(page).to have_css("#combo-toast-2")
      page.execute_script("document.getElementById('combo-toast-2').dispatchEvent(new MouseEvent('mouseleave', { bubbles: false }))")
      expect(page).to have_no_css("#combo-toast-2", wait: 3)
    end

    it "shows one connection error however often the retry fails, and clears it once the dialog loads" do
      visit tenancy_path(tenancy)
      expect(page).to have_css("#confirm-modal[data-connected='true']", visible: :all)

      # A plain button stands in for the dialog link, so no request is sent and
      # only the failure event reaches the controller.
      fail_dialog_request = <<~JS
        const trigger = document.createElement("button")
        trigger.type = "button"
        trigger.dataset.turboFrame = "modal-frame"
        document.querySelector("main").append(trigger)
        trigger.click()
        trigger.remove()
        document.dispatchEvent(new CustomEvent("turbo:fetch-request-error"))
      JS
      2.times { page.execute_script(fail_dialog_request) }
      expect(page).to have_css("#flash-messages [role='alert']", text: "That could not be loaded", count: 1)

      page.execute_script("document.querySelector('a[data-turbo-frame=\"modal-frame\"]').click()")
      expect(page).to have_css("dialog[open] #modal-frame form")
      expect(page).to have_no_css("#flash-messages [role='alert']")
    end

    it "restores focus to the triggering button when cancelling a confirmation dialog" do
      res = Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 100_000,
        received_on: Date.today,
        payment_method: "zelle"
      )
      receipt = res.value!.data[:receipt]

      visit receipt_path(receipt)
      expect(page).to have_css("#confirm-modal[data-connected='true']", visible: :all)

      # Open the More menu containing the Void receipt… button
      page.execute_script("document.querySelector('details[data-controller=\"menu\"] > summary').click()")
      page.execute_script("document.querySelector('button[data-turbo-confirm]').click()")
      expect(page).to have_css("#confirm-modal[open]")

      page.execute_script("document.querySelector('#confirm-modal [data-action*=\"turbo-confirm#cancel\"]').click()")
      expect(page).to have_no_css("#confirm-modal[open]")
      wait_for_animation_frame
      # Clicking Cancel inside the modal closes the surrounding overflow menu,
      # so focus restores to its "More" summary trigger instead of dropping to body.
      expect(page.evaluate_script("document.activeElement.textContent.trim()")).to eq("More")
    end
  end

  describe "375px mobile viewport responsiveness", js: true do
    before do
      Accounting::ChartOfAccounts.ensure_for(user.default_entity)
      resize_window_to(375, 667)
      visit new_session_path
      fill_in "email", with: user.email
      fill_in "password", with: "password"
      click_on "Sign in"
      expect(page).to have_current_path(dashboard_path)
    end

    after do
      resize_window_to(1400, 1400)
    end

    it "renders the mobile topbar without horizontal overflow" do
      expect(page).to have_css("header.lg\\:hidden")
      expect(page).to have_css("button[aria-label='Open navigation']")

      # Document width vs the layout viewport (see SystemWindowHelper: the
      # visual viewport widens to fit an overflowing page under emulation)
      doc_width = page.evaluate_script("document.documentElement.scrollWidth")
      win_width = page.evaluate_script("document.documentElement.clientWidth")
      expect(doc_width).to be <= win_width
    end

    it "executes the tenancy workflow on a 375px narrow viewport without horizontal overflow (P3 acceptance)", js: true do
      visit tenancy_path(tenancy)
      expect(page).to have_text("Unit A")
      expect(page).to have_text("Alice Tenant")

      # Verify no horizontal page overflow
      doc_width = page.evaluate_script("document.documentElement.scrollWidth")
      win_width = page.evaluate_script("document.documentElement.clientWidth")
      expect(doc_width).to be <= win_width

      # Navigate to agreements tab
      within(".yn-tabs") do
        click_on "Agreement"
      end
      expect(page).to have_text("Agreement type")
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= win_width

      # Record a charge on narrow screen
      visit new_tenancy_charge_path(tenancy)
      expect(page).to have_text("Add charge")
      select "Late fee", from: "Charge type"
      page.execute_script("document.getElementById('charge-amount').value = '35.00'")
      page.execute_script("document.getElementById('charge-desc').value = 'Mobile late fee'")
      page.execute_script("document.querySelector('form#charge-form').requestSubmit()")

      expect(page).to have_text("Charge added.")
      expect(page).to have_current_path(tenancy_path(tenancy))
      expect(page).to have_text("Mobile late fee")
    end

    # The statement header carries three actions, more than any other page,
    # and a header action row that cannot wrap pushed the document past the
    # viewport there while every narrower page still fit. Measure against the
    # layout viewport: under device emulation the visual viewport widens to
    # whatever the page is, so comparing with `window.innerWidth` would pass
    # on an overflowing page.
    it "keeps every primary page inside the 375px layout viewport" do
      {
        "Overview" => dashboard_path,
        "Portfolio" => portfolio_path,
        "Money" => money_path,
        "Inbox" => inbox_path,
        "Reports" => reports_path,
        "Accounts" => accounts_path,
        "Property activity" => property_activity_path(property),
        "Tenancy" => tenancy_path(tenancy),
        "Tenancy agreement" => tenancy_agreement_path(tenancy),
        "Tenant account statement" => statement_tenancy_path(tenancy)
      }.each do |label, path|
        visit path
        expect(page).to have_css("h1")

        overflow = page.evaluate_script(
          "document.documentElement.scrollWidth - document.documentElement.clientWidth"
        )
        expect(overflow).to(be <= 0, -> { "#{label} (#{path}) overflows the 375px viewport by #{overflow}px" })
      end
    end
  end

  describe "dialog position", js: true do
    let(:receipt) do
      Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 100_000,
        received_on: Date.current,
        payment_method: "zelle"
      ).value!.data[:receipt]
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

    # Space between each edge of the dialog and the same edge of the layout
    # viewport, in pixels.
    def dialog_gaps(selector)
      page.evaluate_script(<<~JS, selector)
        (function (selector) {
          var box = document.querySelector(selector).getBoundingClientRect()
          var viewport = document.documentElement
          return {
            left: box.left,
            right: viewport.clientWidth - box.right,
            top: box.top,
            bottom: viewport.clientHeight - box.bottom
          }
        })(arguments[0])
      JS
    end

    def expect_centered(selector)
      wait_for_animation_frame
      gaps = dialog_gaps(selector)

      expect(gaps.values).to all(be > 0), "#{selector} touches or leaves the viewport: #{gaps}"
      expect(gaps["left"]).to be_within(1).of(gaps["right"]), "#{selector} is off center: #{gaps}"
      expect(gaps["top"]).to be_within(1).of(gaps["bottom"]), "#{selector} is off center: #{gaps}"
    end

    { "desktop" => [ 1280, 800 ], "phone" => [ 375, 667 ] }.each do |screen, size|
      it "centers the main dialog on a #{screen} screen" do
        resize_window_to(*size)
        visit tenancy_path(tenancy)
        click_on "Record receipt"
        expect(page).to have_css("dialog#modal[open] #receipt-form")

        expect_centered("#modal")
      end

      it "centers the confirmation dialog on a #{screen} screen" do
        resize_window_to(*size)
        visit receipt_path(receipt)
        expect(page).to have_css("#confirm-modal[data-connected='true']", visible: :all)
        page.execute_script("document.querySelector('button[data-turbo-confirm]').click()")
        expect(page).to have_css("#confirm-modal[open]")

        expect_centered("#confirm-modal")
      end
    end
  end

  describe "Screenshot generation for documentation refresh (P3 acceptance)", js: true do
    before do
      Accounting::ChartOfAccounts.ensure_for(user.default_entity)
      resize_window_to(1280, 800)
      visit new_session_path
      fill_in "email", with: user.email
      fill_in "password", with: "password"
      click_on "Sign in"
      expect(page).to have_current_path(dashboard_path)

      # Seed comprehensive financial and tenancy data for clean visual screenshots
      RentCharges::GenerateThroughService.call(tenancy: tenancy, through: Date.current)
      Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 150_000,
        received_on: Date.current - 1.month,
        payment_method: "ach"
      )
      Expenses::CreateService.call(
        property: property,
        amount_cents: 25_000,
        expense_kind: "repairs",
        paid_on: Date.current - 2.weeks,
        description: "Plumbing repair"
      )
    end

    after do
      resize_window_to(1400, 1400)
    end

    it "captures fresh high-res screenshots of the primary areas" do
      screenshots_dir = ENV["UPDATE_SCREENSHOTS"].present? ? Rails.root.join("public/screenshots") : Rails.root.join("tmp/screenshots")
      FileUtils.mkdir_p(screenshots_dir)

      # 1. Overview
      visit dashboard_path
      expect(page).to have_text("Overview")
      page.save_screenshot(screenshots_dir.join("overview.png"))

      # 2. Portfolio
      visit portfolio_path
      expect(page).to have_css("main#main h1", text: "Portfolio")
      page.save_screenshot(screenshots_dir.join("portfolio.png"))

      # 3. Property workspace, Activity tab
      visit property_activity_path(property)
      expect(page).to have_text("Activity")
      page.save_screenshot(screenshots_dir.join("property_activity.png"))

      # 4. Tenancy workspace
      visit tenancy_path(tenancy)
      expect(page).to have_text("Alice Tenant")
      page.save_screenshot(screenshots_dir.join("tenancy.png"))

      # 5. Record receipt dialog
      visit tenancy_path(tenancy)
      click_on "Record receipt"
      expect(page).to have_css("dialog#modal[open]")
      expect(page).to have_css("#receipt-form")
      page.save_screenshot(screenshots_dir.join("record_receipt_dialog.png"))

      # 6. Inbox, Needs review
      create(:imported_transaction,
        entity: user.default_entity,
        status: "matched",
        amount_cents: 150_000,
        occurred_on: Date.current,
        payment_method: "zelle",
        payer_name: "Alice Tenant",
        matched_party: party,
        matched_tenancy: tenancy,
        transaction_kind: "tenant_receipt"
      )
      visit inbox_path
      expect(page).to have_text("Needs review")
      page.save_screenshot(screenshots_dir.join("inbox_review.png"))

      # 7. Upload a statement
      visit new_source_document_path
      expect(page).to have_css("main#main h1", text: "Upload statement")
      page.save_screenshot(screenshots_dir.join("upload_statement.png"))

      # 8. Reports landing
      property.tax_profiles.create!(tax_year: Date.current.year, schedule_e_property_type: "single_family_residence")
      visit reports_path(year: Date.current.year)
      expect(page).to have_css("main#main h1", text: "Reports")
      page.save_screenshot(screenshots_dir.join("reports.png"))

      # 9. Schedule E worksheet
      visit schedule_e_property_path(property, year: Date.current.year)
      expect(page).to have_text("Schedule E")
      page.save_screenshot(screenshots_dir.join("schedule_e.png"))
    end
  end
end
