require "rails_helper"

RSpec.describe "SecurityDeposits", type: :request do
  let(:user) { create(:user) }
  let(:property) { create(:property, entity: user.default_entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:party) { create(:party, entity: user.default_entity) }

  before do
    post session_path, params: { email: user.email, password: "password" }
    Accounting::ChartOfAccounts.ensure_for(user.default_entity)
  end

  describe "GET /tenancies/:tenancy_id/security_deposit/new" do
    it "renders the new form" do
      get new_tenancy_security_deposit_path(tenancy)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Set up security deposit")
    end

    it "redirects to show if deposit requirement already exists" do
      create(:security_deposit, tenancy: tenancy)
      get new_tenancy_security_deposit_path(tenancy)
      expect(response).to redirect_to(tenancy_security_deposit_path(tenancy))
    end
  end

  describe "POST /tenancies/:tenancy_id/security_deposit" do
    it "creates security deposit requirement" do
      expect {
        post tenancy_security_deposit_path(tenancy), params: {
          security_deposit: { required_amount: "2000.00", due_on: Date.current }
        }
      }.to change(SecurityDeposit, :count).by(1)

      expect(response).to redirect_to(tenancy_security_deposit_path(tenancy))
      deposit = tenancy.reload.security_deposit
      expect(deposit.required_amount_cents).to eq(200_000)
    end

    it "renders new with errors on invalid input" do
      post tenancy_security_deposit_path(tenancy), params: {
        security_deposit: { required_amount: "-100", due_on: Date.current }
      }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Set up security deposit")
    end

    # A set-up form left open in a second tab can still be submitted after the
    # deposit exists.
    context "when the tenancy already has a deposit" do
      let!(:deposit) { create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000, due_on: Date.new(2026, 1, 1)) }

      it "explains the conflict and leaves the deposit as it was" do
        expect {
          post tenancy_security_deposit_path(tenancy), params: {
            security_deposit: { required_amount: "2500.00", due_on: "2026-02-01" }
          }
        }.not_to change { SecurityDeposit.pluck(:id, :tenancy_id, :required_amount_cents, :due_on) }

        expect(response).to have_http_status(:unprocessable_content)
        page = Nokogiri::HTML(response.body)
        expect(page.css("[role=alert] li").map(&:text)).to eq([ "A security deposit requirement already exists for this tenancy with different terms" ])
        expect(page.at_css("#security_deposit_required_amount")["value"]).to eq("2500.00")
        expect(page.at_css("#security_deposit_due_on")["value"]).to eq("2026-02-01")
      end

      it "explains an invalid amount and leaves the deposit as it was" do
        expect {
          post tenancy_security_deposit_path(tenancy), params: {
            security_deposit: { required_amount: "0", due_on: "2026-02-01" }
          }
        }.not_to change { SecurityDeposit.pluck(:id, :tenancy_id, :required_amount_cents, :due_on) }

        expect(response).to have_http_status(:unprocessable_content)
        page = Nokogiri::HTML(response.body)
        expect(page.css("[role=alert] li").map(&:text)).to include("Required amount must be greater than zero")
      end
    end
  end

  describe "GET /tenancies/:tenancy_id/security_deposit" do
    it "renders the security deposit dashboard" do
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      get tenancy_security_deposit_path(tenancy)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Security deposit")
      expect(response.body).to include("Record a deposit payment")
    end

    it "opens the deposit payment form, and only that, while money is still to collect" do
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      get tenancy_security_deposit_path(tenancy)

      page = Nokogiri::HTML(response.body)
      expect(page.css("details[open] summary").map { |s| s.text.squish }).to contain_exactly(start_with("Record a deposit payment"))
      expect(page.at_css("#receive_amount")["value"]).to eq("2000.00")
      expect(response.body).to include("Nothing is held yet, so there is nothing to refund.")
      expect(page.at_css("#refund_amount")).to be_nil
    end

    it "preselects the tenant, ahead of every other party" do
      tenant = create(:party, entity: user.default_entity, display_name: "Zed Tenant")
      create(:party, entity: user.default_entity, display_name: "Aardvark Plumbing")
      create(:tenancy_party, tenancy: tenancy, party: tenant, role: "tenant")
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)

      get tenancy_security_deposit_path(tenancy)

      select = Nokogiri::HTML(response.body).at_css("select#receive_party_id")
      expect(select.css("optgroup").first["label"]).to eq("On this tenancy")
      expect(select.at_css("option[selected]").text).to eq("Zed Tenant")
    end

    it "folds every action away once the deposit is fully funded, with no made-up amount" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      post receive_tenancy_security_deposit_path(tenancy), params: {
        party_id: party.id, amount: "2000.00", occurred_on: Date.current
      }
      expect(deposit.reload.held_cents).to eq(200_000)

      get tenancy_security_deposit_path(tenancy)

      page = Nokogiri::HTML(response.body)
      expect(page.css("details[open]")).to be_empty
      expect(page.at_css("#receive_amount")["value"]).to be_nil
      expect(page.at_css("#refund_amount")["value"]).to eq("2000.00")
    end

    it "redirects to new if no deposit exists yet" do
      get tenancy_security_deposit_path(tenancy)
      expect(response).to redirect_to(new_tenancy_security_deposit_path(tenancy))
    end
  end

  describe "GET /tenancies/:tenancy_id/security_deposit/edit" do
    it "renders the edit form before transactions exist" do
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      get edit_tenancy_security_deposit_path(tenancy)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Edit security deposit requirement")
    end

    it "redirects with alert if transactions already exist" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit,
        party: party,
        amount_cents: 100_000,
        occurred_on: Date.current
      )
      get edit_tenancy_security_deposit_path(tenancy)
      expect(response).to redirect_to(tenancy_security_deposit_path(tenancy))
      expect(flash[:alert]).to be_present
    end
  end

  describe "PATCH /tenancies/:tenancy_id/security_deposit" do
    it "updates the requirement" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      patch tenancy_security_deposit_path(tenancy), params: {
        security_deposit: { required_amount: "2500.00", due_on: Date.current }
      }
      expect(response).to redirect_to(tenancy_security_deposit_path(tenancy))
      expect(deposit.reload.required_amount_cents).to eq(250_000)
    end

    it "renders edit with error on invalid input" do
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      patch tenancy_security_deposit_path(tenancy), params: {
        security_deposit: { required_amount: "-500", due_on: Date.current }
      }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Edit security deposit requirement")
    end
  end

  describe "POST /tenancies/:tenancy_id/security_deposit/receive" do
    it "records deposit receipt" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)

      expect {
        post receive_tenancy_security_deposit_path(tenancy), params: {
          party_id: party.id,
          amount: "1000.00",
          occurred_on: Date.current,
          memo: "First half"
        }
      }.to change(SecurityDepositTransaction, :count).by(1)

      expect(response).to redirect_to(tenancy_security_deposit_path(tenancy))
      expect(deposit.held_cents).to eq(100_000)
    end

    it "re-renders the deposit page with the reason and the submitted values on failure" do
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      post receive_tenancy_security_deposit_path(tenancy), params: {
        party_id: party.id,
        amount: "-100",
        occurred_on: Date.current
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('role="alert"')
      expect(response.body).to include("Record a deposit payment")
    end
  end

  describe "POST /tenancies/:tenancy_id/security_deposit/refund" do
    it "records deposit refund" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit,
        party: party,
        amount_cents: 100_000,
        occurred_on: Date.current
      )

      post refund_tenancy_security_deposit_path(tenancy), params: {
        party_id: party.id,
        amount: "500.00",
        occurred_on: Date.current
      }

      expect(response).to redirect_to(tenancy_security_deposit_path(tenancy))
      expect(deposit.held_cents).to eq(50_000)
    end

    it "re-renders the deposit page with the reason and the submitted values on failure" do
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      post refund_tenancy_security_deposit_path(tenancy), params: {
        party_id: party.id,
        amount: "500.00",
        occurred_on: Date.current
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('role="alert"')
      expect(response.body).to include("Record a deposit payment")
    end
  end

  describe "POST /tenancies/:tenancy_id/security_deposit/apply" do
    it "applies deposit to charge" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      charge = Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "other",
        amount_cents: 50_000,
        charge_date: Date.current,
        due_on: Date.current,
        description: "Repairs"
      ).value!.data[:charge]

      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit,
        party: party,
        amount_cents: 100_000,
        occurred_on: Date.current
      )

      post apply_tenancy_security_deposit_path(tenancy), params: {
        charge_id: charge.id,
        amount: "500.00",
        occurred_on: Date.current
      }

      expect(response).to redirect_to(tenancy_security_deposit_path(tenancy))
      expect(deposit.held_cents).to eq(50_000)
      expect(tenancy.current_balance_cents).to eq(0)
    end

    it "re-renders the deposit page with the reason and the submitted values on failure" do
      create(:security_deposit, tenancy: tenancy, required_amount_cents: 200_000)
      post apply_tenancy_security_deposit_path(tenancy), params: {
        charge_id: 999_999,
        amount: "500.00",
        occurred_on: Date.current
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('role="alert"')
      expect(response.body).to include("Record a deposit payment")
    end
  end
end
