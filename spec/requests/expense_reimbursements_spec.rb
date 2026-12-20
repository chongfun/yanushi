require "rails_helper"

RSpec.describe "ExpenseReimbursements", type: :request do
  let(:user) { create(:user) }
  let(:property) { create(:property, entity: user.default_entity) }
  let(:unit1) { create(:rentable_unit, property: property) }
  let(:unit2) { create(:rentable_unit, property: property) }
  let(:tenancy1) { create(:tenancy, rentable_unit: unit1) }
  let(:tenancy2) { create(:tenancy, rentable_unit: unit2) }
  let(:expense) { create(:expense, :posted, property: property, amount_cents: 30_000) }

  let(:other_user) { create(:user) }
  let(:other_property) { create(:property, entity: other_user.default_entity) }
  let(:other_unit) { create(:rentable_unit, property: other_property) }
  let(:other_tenancy) { create(:tenancy, rentable_unit: other_unit) }
  let(:other_expense) { create(:expense, :posted, property: other_property, amount_cents: 20_000) }

  before do
    sign_in_as(user)
  end

  describe "GET /expenses/:expense_id/reimbursements/new" do
    it "renders a successful response" do
      get new_expense_reimbursement_path(expense)
      expect(response).to be_successful
      expect(response.body).to include("Add reimbursement charge")
    end

    it "redirects when expense is already fully reimbursed" do
      Charges::CreateReimbursementService.call(
        expense: expense,
        tenancy: tenancy1,
        amount_cents: 30_000,
        charge_date: Date.current,
        due_on: Date.current
      )

      get new_expense_reimbursement_path(expense)
      expect(response).to redirect_to(expense_path(expense))
      expect(flash[:alert]).to include("already been fully reimbursed")
    end

    it "redirects when expense is voided or superseded" do
      voided_exp = create(:expense, :voided, property: property, amount_cents: 10_000)
      get new_expense_reimbursement_path(voided_exp)
      expect(response).to redirect_to(expense_path(voided_exp))
      expect(flash[:alert]).to include("Cannot reimburse a voided or corrected expense")
    end

    it "renders new successfully for unit-scoped expense" do
      unit_exp = create(:expense, :posted, property: property, rentable_unit: unit1, amount_cents: 10_000)
      get new_expense_reimbursement_path(unit_exp)
      expect(response).to be_successful
    end
  end

  describe "POST /expenses/:expense_id/reimbursements" do
    it "creates a reimbursement charge for a tenancy on the same property" do
      expect {
        post expense_reimbursements_path(expense), params: {
          charge: {
            tenancy_id: tenancy1.id,
            amount: "150.00",
            charge_date: Date.current,
            due_on: Date.current,
            description: "Water bill - Unit 1 share"
          }
        }
      }.to change(Charge, :count).by(1)

      expect(response).to redirect_to(expense_path(expense))
      charge = Charge.last
      expect(charge.charge_kind).to eq("reimbursement")
      expect(charge.amount_cents).to eq(15_000)
      expect(charge.source_expense).to eq(expense)
      expect(charge.tenancy).to eq(tenancy1)
    end

    it "ignores submitted amount_cents parameter and creates with amount" do
      expect {
        post expense_reimbursements_path(expense), params: {
          charge: {
            tenancy_id: tenancy1.id,
            amount: "150.00",
            amount_cents: 1,
            charge_date: Date.current,
            due_on: Date.current,
            description: "Water bill - Unit 1 share"
          }
        }
      }.to change(Charge, :count).by(1)

      charge = Charge.last
      expect(charge.amount_cents).to eq(15_000)
      expect(charge.amount).to eq(150.00)
    end

    it "rejects reimbursement amount exceeding remaining reimbursable amount" do
      post expense_reimbursements_path(expense), params: {
        charge: {
          tenancy_id: tenancy1.id,
          amount: "400.00",
          charge_date: Date.current,
          due_on: Date.current
        }
      }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("exceeds remaining reimbursable amount")
    end

    it "allows creating multiple reimbursement charges for different tenancies on the same expense" do
      Charges::CreateReimbursementService.call(
        expense: expense,
        tenancy: tenancy1,
        amount_cents: 15_000,
        charge_date: Date.current,
        due_on: Date.current,
        description: "Unit 1 share"
      )

      expect {
        post expense_reimbursements_path(expense), params: {
          charge: {
            tenancy_id: tenancy2.id,
            amount: "150.00",
            charge_date: Date.current,
            due_on: Date.current,
            description: "Unit 2 share"
          }
        }
      }.to change(Charge, :count).by(1)

      expect(expense.reload.reimbursement_charges.count).to eq(2)
    end

    it "rejects creating a reimbursement charge for a tenancy on a different property" do
      expect {
        post expense_reimbursements_path(expense), params: {
          charge: {
            tenancy_id: other_tenancy.id,
            amount: "150.00",
            charge_date: Date.current,
            due_on: Date.current
          }
        }
      }.not_to change(Charge, :count)

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "renders new with 422 when tenancy is missing" do
      post expense_reimbursements_path(expense), params: {
        charge: {
          tenancy_id: "",
          amount: "150.00",
          charge_date: Date.current,
          due_on: Date.current
        }
      }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "renders new with 422 on service validation error" do
      post expense_reimbursements_path(expense), params: {
        charge: {
          tenancy_id: tenancy1.id,
          amount: "-50.00",
          charge_date: Date.current,
          due_on: Date.current
        }
      }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "creates a reimbursement for a unit-scoped expense" do
      unit_exp = create(:expense, :posted, property: property, rentable_unit: unit1, amount_cents: 10_000)
      post expense_reimbursements_path(unit_exp), params: {
        charge: {
          tenancy_id: tenancy1.id,
          amount: "50.00",
          charge_date: Date.current,
          due_on: Date.current
        }
      }
      expect(response).to redirect_to(expense_path(unit_exp))
      expect(unit_exp.reload.reimbursement_charges.count).to eq(1)
    end
  end

  describe "split expense reimbursement caps" do
    it "caps the reimbursement form and show page at deductible lines for a PITI expense" do
      piti = Expenses::CreateService.call(
        entity: user.default_entity,
        payment_account: user.default_entity.default_operating_account,
        paid_on: Date.new(2026, 2, 1),
        amount: "2500.00",
        vendor_name: "PITI Lender",
        lines: [
          { property: property, line_kind: "mortgage_principal", amount: "800.00" },
          { property: property, line_kind: "mortgage_interest", amount: "1200.00" },
          { property: property, line_kind: "escrow_funding", amount: "500.00" }
        ]
      ).value!.data[:expense]

      expect(piti.reimbursable_cents).to eq(120_000)
      expect(piti.remaining_reimbursable_cents).to eq(120_000)

      get expense_path(piti)
      expect(response).to be_successful
      expect(response.body).to include("$0.00 of $1,200.00 billed")
      expect(response.body).to include("Add reimbursement charge")

      get new_expense_reimbursement_path(piti)
      expect(response).to be_successful
      expect(response.body).to include("$1,200.00 still available.")
      expect(response.body).to include('value="1200.00"')
      expect(response.body).to include('max="1200.0"')

      expect(Charges::CreateReimbursementService.call(expense: piti, tenancy: tenancy1, amount: "1200.00")).to be_success

      expect(piti.reload.fully_reimbursed?).to be(true)
      expect(piti.remaining_reimbursable_cents).to eq(0)

      get expense_path(piti)
      expect(response.body).to include("$1,200.00 of $1,200.00 billed")
      expect(response.body).to include("Fully Reimbursed")
      expect(response.body).not_to include("Add reimbursement charge")

      get new_expense_reimbursement_path(piti)
      expect(response).to redirect_to(expense_path(piti))
      expect(flash[:alert]).to include("already been fully reimbursed")
    end

    it "hides Add reimbursement charge and redirects when a split expense has no deductible lines" do
      non_deductible = Expenses::CreateService.call(
        entity: user.default_entity,
        payment_account: user.default_entity.default_operating_account,
        paid_on: Date.new(2026, 2, 1),
        amount: "1300.00",
        lines: [
          { property: property, line_kind: "mortgage_principal", amount: "800.00" },
          { property: property, line_kind: "escrow_funding", amount: "500.00" }
        ]
      ).value!.data[:expense]

      expect(non_deductible.reimbursable_cents).to eq(0)
      expect(non_deductible.remaining_reimbursable_cents).to eq(0)

      get expense_path(non_deductible)
      expect(response.body).not_to include("Add reimbursement charge")

      get new_expense_reimbursement_path(non_deductible)
      expect(response).to redirect_to(expense_path(non_deductible))
      expect(flash[:alert]).to include("no reimbursable amount available")
    end

    it "prefills the selected tenancy's cap for a multi-property split expense" do
      tenancy1
      prop_b = create(:property, entity: user.default_entity, address: "200 Prop B")
      unit_b = create(:rentable_unit, property: prop_b)
      tenancy_b = create(:tenancy, rentable_unit: unit_b)

      shared = Expenses::CreateService.call(
        entity: user.default_entity,
        payment_account: user.default_entity.default_operating_account,
        paid_on: Date.new(2026, 3, 1),
        amount: "1000.00",
        lines: [
          { property: property, line_kind: "insurance", amount: "600.00" },
          { property: prop_b, line_kind: "insurance", amount: "400.00" }
        ]
      ).value!.data[:expense]

      get new_expense_reimbursement_path(shared)
      expect(response).to be_successful
      expect(response.body).to include("$600.00 still available.")
      expect(response.body).to include('value="600.00"')
      decoded_body = CGI.unescapeHTML(response.body)
      expect(decoded_body).to include(%("#{tenancy_b.id}":40000))
      expect(decoded_body).to include(%("#{tenancy1.id}":60000))
    end
  end
end
