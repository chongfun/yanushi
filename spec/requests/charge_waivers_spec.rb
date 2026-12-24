require "rails_helper"

RSpec.describe "Charge forgiveness", type: :request do
  let(:user) { create(:user) }
  let(:property) { create(:property, entity: user.default_entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:party) { create(:party, entity: user.default_entity) }
  let!(:tenancy_party) { create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant", effective_from: tenancy.commencement_date) }

  let(:charge) do
    Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "other",
      amount_cents: 10_000,
      charge_date: Date.new(2026, 11, 1),
      description: "Key replacement"
    ).value!.data[:charge]
  end

  def forgive(cents = 2_500, memo: "Goodwill")
    ChargeWaivers::CreateService.call(charge: charge, amount_cents: cents, occurred_on: Date.new(2026, 11, 10), memo: memo).value!.data
  end

  before do
    Accounting::ChartOfAccounts.ensure_for(user.default_entity)
    sign_in_as(user)
  end

  describe "GET /charges/:id" do
    it "offers to forgive up to the smaller of the charge left and the balance owed" do
      get charge_path(charge)

      expect(response).to be_successful
      expect(response.body).to include("Forgive part of this charge")
      expect(response.body).to include(%(value="100.00"))
      expect(response.body).to include(%(min="2026-11-01"))
      expect(response.body).not_to include(%(<details class="yn-disclosure yn-surface p-4" open))
    end

    it "lists forgiveness on the charge with its total" do
      forgive

      get charge_path(charge)

      expect(response.body).to include("Forgiven")
      expect(response.body).to include("$25.00")
      expect(response.body).to include("Goodwill")
      expect(response.body).to include(void_charge_waiver_path(charge, charge.waivers.first))
      expect(response.body).to include(%(value="75.00"))
    end

    it "shows the deposit applied to the charge" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 50_000)
      SecurityDepositTransactions::ReceiveService.call(security_deposit: deposit, party: party, amount_cents: 50_000, occurred_on: Date.new(2026, 1, 1))
      SecurityDepositTransactions::ApplyService.call(security_deposit: deposit, charge: charge, amount_cents: 4_000, occurred_on: Date.new(2026, 11, 2))

      get charge_path(charge)

      expect(response.body).to include("Deposit applied")
      expect(response.body).to include(%(value="60.00"))
    end

    it "explains when nothing is left to forgive" do
      forgive(10_000)

      get charge_path(charge)

      expect(response.body).to include("Nothing can be forgiven right now")
      expect(response.body).not_to include(%(action="#{charge_waivers_path(charge)}"))
    end

    it "does not offer forgiveness on a voided charge" do
      charge
      Charges::VoidService.call(charge: charge)

      get charge_path(charge)

      expect(response.body).not_to include("charge-forgiveness-heading")
    end

    it "still lists past forgiveness on a voided charge" do
      waiver = forgive[:waiver]
      ChargeWaivers::VoidService.call(waiver: waiver)
      Charges::VoidService.call(charge: charge.reload)

      get charge_path(charge)

      expect(response.body).to include("charge-forgiveness-heading")
      expect(response.body).to include("Voided")
      expect(response.body).not_to include("Forgive part of this charge")
    end

    it "explains when a future-dated charge cannot be forgiven yet" do
      future_charge = Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "other",
        amount_cents: 10_000,
        charge_date: Date.current + 5.days,
        description: "Future charge"
      ).value!.data[:charge]

      get charge_path(future_charge)

      expect(response).to be_successful
      expect(response.body).to include("cannot be forgiven before its charge date")
      expect(response.body).not_to include(%(action="#{charge_waivers_path(future_charge)}"))
    end
  end

  describe "POST /charges/:charge_id/waivers" do
    it "forgives the amount and returns to the charge" do
      post charge_waivers_path(charge), params: { waiver: { amount: "25.00", occurred_on: "2026-11-10", memo: "Goodwill" } }

      expect(response).to redirect_to(charge_path(charge))
      expect(response).to have_http_status(:see_other)
      expect(flash[:notice]).to eq("Forgave $25.00 of this charge.")
      expect(charge.waivers.active.sum(:amount_cents)).to eq(2_500)
      expect(tenancy.balance_cents).to eq(7_500)
    end

    it "re-renders the charge with the reason and what was typed when it fails" do
      post charge_waivers_path(charge), params: { waiver: { amount: "200.00", occurred_on: "2026-11-10", memo: "Too much" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("exceeds what is left of this charge")
      expect(response.body).to include(%(<details class="yn-disclosure yn-surface p-4" open))
      expect(response.body).to include(%(value="200.00"))
      expect(response.body).to include(%(value="Too much"))
      expect(response.body).to include(%(aria-invalid="true"))
      expect(ChargeWaiver.count).to eq(0)
    end

    it "keeps the form when the failure leaves nothing to forgive" do
      forgive(10_000)

      post charge_waivers_path(charge), params: { waiver: { amount: "1.00", occurred_on: "2026-11-10" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("exceeds what is left of this charge")
      expect(response.body).to include(%(action="#{charge_waivers_path(charge)}"))
    end

    it "rejects another user's charge" do
      other_tenancy = create(:tenancy, rentable_unit: create(:rentable_unit, property: create(:property, entity: create(:user).default_entity)))
      other_charge = Charges::CreateService.call(
        tenancy: other_tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1)
      ).value!.data[:charge]

      post charge_waivers_path(other_charge), params: { waiver: { amount: "1.00", occurred_on: "2026-11-10" } }

      expect(response).to have_http_status(:not_found)
      expect(ChargeWaiver.count).to eq(0)
    end

    it "returns 422 instead of 500 when waiver params are malformed" do
      post charge_waivers_path(charge), params: { waiver: "not-a-hash" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(ChargeWaiver.count).to eq(0)
    end
  end

  describe "POST /charges/:charge_id/waivers/:id/void" do
    it "voids the forgiveness so the amount is owed again" do
      waiver = forgive[:waiver]

      post void_charge_waiver_path(charge, waiver)

      expect(response).to redirect_to(charge_path(charge))
      expect(flash[:notice]).to eq("Forgiveness voided. That amount is owed again.")
      expect(waiver.reload).to be_voided
      expect(tenancy.balance_cents).to eq(10_000)
    end

    it "reports a void that cannot be done" do
      waiver = forgive[:waiver]
      ChargeWaivers::VoidService.call(waiver: waiver, reason: "First")

      post void_charge_waiver_path(charge, waiver), params: { reason: "Second" }

      expect(response).to redirect_to(charge_path(charge))
      expect(flash[:alert]).to eq("Could not void forgiveness: This forgiveness was already voided")
    end

    it "only voids forgiveness that belongs to the charge" do
      waiver = forgive[:waiver]
      other_charge = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 5_000, charge_date: Date.new(2026, 11, 1)
      ).value!.data[:charge]

      post void_charge_waiver_path(other_charge, waiver)

      expect(response).to have_http_status(:not_found)
      expect(waiver.reload).not_to be_voided
    end
  end

  describe "forgiveness in tenancy activity and the ledger" do
    it "appears in the tenancy activity and links back to the charge" do
      forgive

      get tenancy_path(tenancy)

      expect(response.body).to include("Goodwill")
      expect(response.body).to include("Charge forgiven")
      expect(response.body).to include(charge_path(charge))
    end

    it "links its journal entry to the forgiven charge" do
      entry = forgive[:journal_entry]

      get journal_entry_path(entry)

      expect(response.body).to include("Forgiveness on Charge ##{charge.id}")
      expect(response.body).to include(charge_path(charge))
    end
  end
end
