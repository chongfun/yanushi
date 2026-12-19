require "rails_helper"

RSpec.describe "Financial Accounts and Transfers", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:party) { create(:party, entity: entity) }
  let!(:tenancy) do
    t = create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1))
    create(:tenancy_party, tenancy: t, party: party)
    t
  end

  before { sign_in_as(user) }

  describe "financial account CRUD" do
    it "creates and updates operating checking, escrow, and credit card accounts, and blocks editing system accounts" do
      get new_account_path
      expect(response).to have_http_status(:ok)

      post accounts_path, params: {
        account: {
          name: "First Republic Checking",
          account_subtype: "operating_cash",
          institution_name: "First Republic",
          last_four: "1122"
        }
      }
      expect(response).to redirect_to(accounts_path)
      checking = entity.accounts.find_by!(name: "First Republic Checking")
      expect(checking.account_type).to eq("asset")
      expect(checking.account_subtype).to eq("operating_cash")

      post accounts_path, params: {
        account: {
          name: "Tenant Escrow Account",
          account_subtype: "escrow_cash",
          institution_name: "First Republic",
          last_four: "3344"
        }
      }
      expect(response).to redirect_to(accounts_path)

      post accounts_path, params: {
        account: {
          name: "Chase Ink Card",
          account_subtype: "credit_card",
          institution_name: "Chase",
          last_four: "5566"
        }
      }
      expect(response).to redirect_to(accounts_path)
      card = entity.accounts.find_by!(name: "Chase Ink Card")
      expect(card.account_type).to eq("liability")

      get edit_account_path(card)
      expect(response).to have_http_status(:ok)

      patch account_path(card), params: {
        account: { name: "Chase Ink Preferred", last_four: "7788", active: "1" }
      }
      expect(response).to redirect_to(accounts_path)
      expect(card.reload.name).to eq("Chase Ink Preferred")
      expect(card.last_four).to eq("7788")

      # Duplicate name triggers unique key suffix generation
      post accounts_path, params: {
        account: { name: "First Republic Checking", account_subtype: "operating_cash" }
      }
      expect(response).to redirect_to(accounts_path)

      # Invalid create (blank name -> 422) and invalid update (bad last_four -> 422)
      post accounts_path, params: { account: { name: "", account_subtype: "operating_cash" } }
      expect(response).to have_http_status(:unprocessable_content)

      patch account_path(card), params: { account: { name: "Chase Ink", last_four: "abc" } }
      expect(response).to have_http_status(:unprocessable_content)

      # Invalid subtype returns 422
      post accounts_path, params: {
        account: { name: "Hack System", account_subtype: "system" }
      }
      expect(response).to have_http_status(:unprocessable_content)

      # System account cannot be edited via financial account UI
      repairs = entity.accounts.find_by!(key: "expense_repairs")
      get edit_account_path(repairs)
      expect(response).to have_http_status(:not_found)

      patch account_path(repairs), params: { account: { name: "Nope" } }
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "receipts, expenses, escrow custody, Schedule E, and transfers workflow" do
    let!(:checking) { create(:account, :operating_cash, entity: entity, name: "Operating Checking", last_four: "1001") }
    let!(:escrow) { create(:account, :escrow_cash, entity: entity, name: "Security Escrow", last_four: "2002") }
    let!(:card) { create(:account, :credit_card, entity: entity, name: "Amex Landlord", last_four: "3003") }

    it "routes receipts to custom checking, expenses to credit card, tracks escrow custody, excludes transfers from Schedule E, and supports transfer lifecycle" do
      # 1. Rent receipt into custom checking account -> included on Schedule E Line 3
      post receipts_path, params: {
        receipt: {
          tenancy_id: tenancy.id,
          payer_party_id: party.id,
          payment_account_id: checking.id,
          amount: "2000.00",
          received_on: "2026-03-05",
          payment_method: "ach"
        }
      }
      expect(response).to have_http_status(:see_other).or have_http_status(:found)
      receipt = entity.receipts.last!
      expect(receipt.payment_account).to eq(checking)

      # 2. Repairs expense on credit card -> included on Schedule E Line 14
      post expenses_path, params: {
        expense: {
          property_id: property.id,
          payment_account_id: card.id,
          expense_kind: "repairs",
          amount: "320.00",
          paid_on: "2026-03-10",
          vendor_name: "Ace Plumbing"
        }
      }
      expect(response).to have_http_status(:found).or have_http_status(:see_other)
      expense = Expense.last!
      expect(expense.payment_account).to eq(card)

      # 3. Credit card payoff transfer (Operating Checking -> Amex) -> excluded from Schedule E
      get new_transfer_path
      expect(response).to have_http_status(:ok)

      post transfers_path, params: {
        transfer: {
          from_account_id: checking.id,
          to_account_id: card.id,
          amount: "320.00",
          occurred_on: "2026-03-20",
          memo: "Pay off Amex",
          external_reference: "XFER-1"
        }
      }
      transfer = entity.transfers.last!
      expect(response).to redirect_to(transfer_path(transfer))

      # 4. Security deposit received in operating checking first -> Escrow Custody shows shortfall
      sec_dep = tenancy.security_deposit || create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
      post receive_tenancy_security_deposit_path(tenancy), params: {
        party_id: party.id,
        payment_account_id: entity.default_operating_account.id,
        amount: "1000.00",
        occurred_on: "2026-03-01"
      }
      expect(response).to redirect_to(tenancy_security_deposit_path(tenancy))

      get accounts_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Escrow Custody Check:")
      expect(response.body).to include("Shortfall of")

      # Move $1000 to escrow -> Escrow Custody becomes funded
      post transfers_path, params: {
        transfer: {
          from_account_id: entity.default_operating_account.id,
          to_account_id: escrow.id,
          amount: "1000.00",
          occurred_on: "2026-03-02",
          memo: "Fund security deposit escrow"
        }
      }

      get accounts_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Escrow Custody Check:")
      expect(response.body).to include("Funded")

      # 5. Schedule E reflects $2000 rents received and $320 repairs, zero transfer impact
      schedule_e = TaxReporting::ScheduleEQuery.call(property: property, tax_year: 2026)
      expect(schedule_e.rents_received_cents).to eq(200_000)
      expect(schedule_e.expenses_by_category_cents[:repairs]).to eq(32_000)
      expect(schedule_e.total_expenses_cents).to eq(32_000)
      expect(schedule_e.net_income_cents).to eq(168_000)
      expect(schedule_e.review_items).to be_empty

      # 6. Transfers index, show, correction, and void
      get transfers_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Internal Transfers")
      expect(response.body).to include("Amex Landlord")

      get transfer_path(transfer)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Pay off Amex")

      get correction_transfer_path(transfer)
      expect(response).to have_http_status(:ok)

      post correct_transfer_path(transfer), params: {
        transfer: {
          from_account_id: checking.id,
          to_account_id: card.id,
          amount: "300.00",
          occurred_on: "2026-03-21",
          memo: "Partial payoff"
        }
      }
      replacement = entity.transfers.order(:id).last!
      expect(response).to redirect_to(transfer_path(replacement))

      post void_transfer_path(replacement), params: { reason: "Recorded in error" }
      expect(response).to redirect_to(transfers_path)
      expect(replacement.reload).to be_voided

      # Invalid create renders 422
      post transfers_path, params: {
        transfer: {
          from_account_id: checking.id,
          to_account_id: checking.id,
          amount: "50.00",
          occurred_on: "2026-03-22"
        }
      }
      expect(response).to have_http_status(:unprocessable_content)

      # Invalid correction on active transfer renders 422
      fresh_xfer = Transfers::CreateService.call(
        entity: entity,
        from_account: checking,
        to_account: card,
        amount: "75.00",
        occurred_on: "2026-03-23"
      ).value!.data[:transfer]

      post correct_transfer_path(fresh_xfer), params: {
        transfer: {
          from_account_id: checking.id,
          to_account_id: checking.id,
          amount: "75.00",
          occurred_on: "2026-03-23"
        }
      }
      expect(response).to have_http_status(:unprocessable_content)

      # Voided transfer blocks correction routes and repeated void redirects with alert
      get correction_transfer_path(replacement)
      expect(response).to redirect_to(transfer_path(replacement))

      post correct_transfer_path(replacement), params: { transfer: { amount: "100.00" } }
      expect(response).to redirect_to(transfer_path(replacement))

      post void_transfer_path(replacement), params: { reason: "Already voided" }
      expect(response).to redirect_to(transfer_path(replacement))
      follow_redirect!
      expect(response.body).to include("Transfer has already been voided")
    end
  end
end
