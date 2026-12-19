require "rails_helper"

RSpec.describe "Accounting Period Locking", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:party) { create(:party, entity: entity) }
  let(:tenancy) do
    t = create(:tenancy, rentable_unit: unit, agreement_type: "month_to_month", commencement_date: Date.new(2025, 1, 1), termination_date: nil)
    create(:tenancy_party, tenancy: t, party: party)
    t
  end

  before do
    sign_in_as(user)
    tenancy
  end

  describe "Settings close and reopen workflow" do
    it "closes and reopens an accounting period and renders audit history" do
      post close_accounting_period_path, params: {
        accounting_period: { closed_through: "2025-12-31", reason: "Filed 2025 taxes" }
      }
      expect(response).to redirect_to(settings_path)
      expect(entity.reload.books_closed_through).to eq(Date.new(2025, 12, 31))

      get settings_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("December 31, 2025")
      expect(response.body).to include("Filed 2025 taxes")

      post reopen_accounting_period_path, params: {
        accounting_period: { reason: "Amending 2025 return" }
      }
      expect(response).to redirect_to(settings_path)
      expect(entity.reload.books_closed_through).to be_nil
    end

    it "shows alert when closing with an invalid date or reopening without reason" do
      post close_accounting_period_path, params: { accounting_period: { closed_through: "invalid" } }
      expect(response).to redirect_to(settings_path)
      follow_redirect!
      expect(response.body).to include("Close date must be a valid date")

      post close_accounting_period_path, params: { accounting_period: { closed_through: "2025-12-31" } }
      post reopen_accounting_period_path, params: { accounting_period: { reason: "" } }
      expect(response).to redirect_to(settings_path)
      follow_redirect!
      expect(response.body).to include("A reason is required to reopen")
    end
  end

  describe "Reports lock and reopen workflow" do
    it "allows locking and reopening a ready tax year from Reports" do
      create(:property_tax_profile, property: property, tax_year: 2025, schedule_e_property_type: "single_family_residence")

      get reports_path(year: 2025)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Lock tax year 2025")

      post close_accounting_period_path(return_to: "reports", year: 2025), params: {
        accounting_period: { closed_through: "2025-12-31", reason: "Filed 2025 Schedule E" }
      }
      expect(response).to redirect_to(reports_path(year: 2025))
      follow_redirect!
      expect(response.body).to include("Tax year 2025 locked")

      post reopen_accounting_period_path(return_to: "reports", year: 2025), params: {
        accounting_period: { closed_through: "2024-12-31", reason: "Amend 2025" }
      }
      expect(response).to redirect_to(reports_path(year: 2025))
      expect(entity.reload.books_closed_through).to eq(Date.new(2024, 12, 31))

      post close_accounting_period_path(return_to: "reports"), params: {
        accounting_period: { closed_through: "2024-01-01" }
      }
      expect(response).to redirect_to(reports_path(year: Date.current.year - 1))
    end
  end

  describe "enforcing locks across ledger and tax workflows" do
    it "blocks backdated expense/receipt/charge writes, voids, corrections, and tax edits until reopened" do
      exp_res = Expenses::CreateService.call(
        property: property,
        expense_kind: "repairs",
        amount_cents: 25_000,
        paid_on: Date.new(2025, 6, 15),
        description: "Plumbing repair"
      )
      expense = exp_res.value!.data[:expense]

      rec_res = Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 100_000,
        received_on: Date.new(2025, 6, 1),
        payment_method: "check"
      )
      receipt = rec_res.value!.data[:receipt]

      chg_res = Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "late_fee",
        amount_cents: 5_000,
        charge_date: Date.new(2025, 6, 5)
      )
      charge = chg_res.value!.data[:charge]

      tax_profile = create(:property_tax_profile, property: property, tax_year: 2025, schedule_e_property_type: "single_family_residence")

      unmapped_acct = entity.accounts.create!(name: "Cap Improvements", key: "cap_improvements_#{SecureRandom.hex(2)}", account_type: "expense")
      review_entry = create(:journal_entry, entity: entity, occurred_on: Date.new(2025, 7, 1), event_type: "custom_expense", source: property)
      create(:posting, journal_entry: review_entry, property: property, amount_cents: 12_000, account: unmapped_acct)
      create(:posting, journal_entry: review_entry, property: property, amount_cents: -12_000, account: entity.accounts.find_by!(key: "cash"))
      resolution = PropertyTaxReviewResolution.create!(
        property: property,
        journal_entry: review_entry,
        tax_year: 2025,
        treatment: "exclude"
      )

      # Close 2025
      post close_accounting_period_path, params: {
        accounting_period: { closed_through: "2025-12-31", reason: "2025 filed" }
      }

      # Transaction show page renders closed period notice
      get expense_path(expense)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Closed Period.")

      # Blocked: new backdated expense & backdated charge
      expect {
        post property_expenses_path(property), params: {
          expense: { expense_kind: "repairs", amount: "100.00", paid_on: "2025-08-01", description: "Backdated" }
        }
      }.not_to change(Expense, :count)
      expect(response).to have_http_status(:unprocessable_content)

      expect {
        post tenancy_charges_path(tenancy), params: {
          charge: { charge_kind: "late_fee", amount: "50.00", charge_date: "2025-08-01", due_on: "2025-08-01" }
        }
      }.not_to change(Charge, :count)
      expect(response).to have_http_status(:unprocessable_content)

      # Blocked: voiding 2025 expense & receipt
      post void_expense_path(expense)
      expect(response).to redirect_to(expense_path(expense))
      expect(expense.reload.voided?).to be(false)

      post void_receipt_path(receipt)
      expect(response).to redirect_to(receipt_path(receipt))
      expect(receipt.reload.voided?).to be(false)

      # Blocked: voiding a 2025 charge on its 2025 date or when current date is closed
      closed_charge_void = Charges::VoidService.call(charge: charge, occurred_on: Date.new(2025, 6, 5))
      expect(closed_charge_void).to be_failure
      expect(closed_charge_void.failure.code).to eq(:period_closed)
      expect(charge.reload.voided?).to be(false)

      post close_accounting_period_path, params: {
        accounting_period: { closed_through: Date.current.to_s, reason: "Close current year too" }
      }
      post void_charge_path(charge)
      expect(response).to redirect_to(tenancy_path(tenancy))
      expect(charge.reload.voided?).to be(false)

      # Blocked: editing 2025 tax profile
      patch property_tax_profile_path(property, tax_profile), params: {
        property_tax_profile: { schedule_e_property_type: "commercial" }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(tax_profile.reload.schedule_e_property_type).to eq("single_family_residence")

      # Blocked: destroying 2025 tax review resolution (HTML & Turbo Stream)
      expect {
        delete property_tax_review_resolution_path(property, resolution)
      }.not_to change(PropertyTaxReviewResolution, :count)
      expect(response).to redirect_to(schedule_e_property_path(property, year: 2025))

      expect {
        delete property_tax_review_resolution_path(property, resolution), as: :turbo_stream
      }.not_to change(PropertyTaxReviewResolution, :count)
      expect(response).to have_http_status(:unprocessable_content)

      # Reopen with reason -> operations succeed again
      post reopen_accounting_period_path, params: {
        accounting_period: { reason: "Filing amended 2025 Schedule E" }
      }
      expect(entity.reload.books_closed_through).to be_nil

      post void_expense_path(expense)
      expect(expense.reload.voided?).to be(true)

      expect {
        delete property_tax_review_resolution_path(property, resolution, return_to_year: "bad")
      }.to change(PropertyTaxReviewResolution, :count).by(-1)
      expect(response).to redirect_to(schedule_e_property_path(property, year: 2025))
    end
  end
end
