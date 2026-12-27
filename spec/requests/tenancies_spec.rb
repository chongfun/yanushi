require "rails_helper"

RSpec.describe "Tenancies", type: :request do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:property) { create(:property, entity: user.default_entity) }
  let(:other_property) { create(:property, entity: other_user.default_entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:other_unit) { create(:rentable_unit, property: other_property) }
  let(:party) { create(:party, entity: user.default_entity) }
  let!(:tenancy) do
    create(:tenancy,
      rentable_unit: unit,
      agreement_type: "fixed_term",
      commencement_date: Date.current.beginning_of_month,
      termination_date: Date.current.beginning_of_month + 1.year
    )
  end
  let!(:rent_term) do
    create(:rent_term,
      tenancy: tenancy,
      amount_cents: 150_000,
      effective_from: Date.current.beginning_of_month,
      effective_until: Date.current.beginning_of_month + 1.year
    )
  end
  let!(:tenancy_party) do
    create(:tenancy_party,
      tenancy: tenancy,
      party: party,
      role: "tenant",
      effective_from: tenancy.commencement_date,
      effective_until: tenancy.termination_date
    )
  end

  before do
    sign_in_as(user)
  end

  describe "GET /tenancies" do
    it "renders a successful response" do
      get tenancies_url
      expect(response).to be_successful
    end

    it "filters by status and property and ignores bogus or foreign property ids" do
      other_prop = create(:property, entity: user.default_entity, address: "200 Oak Ave")
      upcoming_unit = create(:rentable_unit, property: other_prop, name: "Upcoming Unit")
      upcoming = create(:tenancy, :month_to_month, rentable_unit: upcoming_unit, commencement_date: Date.current + 1.month)
      past_unit = create(:rentable_unit, property: other_prop, name: "Past Unit")
      past = create(:tenancy, rentable_unit: past_unit, agreement_type: "fixed_term",
        commencement_date: Date.current - 1.year, termination_date: Date.current - 1.month)

      get tenancies_url(status: "active")
      expect(response.body).to include("tenancy_#{tenancy.id}")
      expect(response.body).not_to include("tenancy_#{upcoming.id}")
      expect(response.body).not_to include("tenancy_#{past.id}")

      get tenancies_url(status: "upcoming")
      expect(response.body).to include("tenancy_#{upcoming.id}")
      expect(response.body).not_to include("tenancy_#{tenancy.id}")
      expect(response.body).not_to include("tenancy_#{past.id}")

      get tenancies_url(status: "past")
      expect(response.body).to include("tenancy_#{past.id}")
      expect(response.body).not_to include("tenancy_#{tenancy.id}")
      expect(response.body).not_to include("tenancy_#{upcoming.id}")

      get tenancies_url(property_id: other_prop.id)
      expect(response.body).to include("tenancy_#{upcoming.id}")
      expect(response.body).to include("tenancy_#{past.id}")
      expect(response.body).not_to include("tenancy_#{tenancy.id}")

      get tenancies_url(property_id: other_property.id, status: "bogus")
      expect(response.body).to include("tenancy_#{tenancy.id}")
      expect(response.body).to include("tenancy_#{upcoming.id}")
      expect(response.body).to include("tenancy_#{past.id}")

      get tenancies_url(property_id: property.id, status: "past")
      expect(response.body).to include("No tenancies match these filters")
    end

    it "preserves active filters in pagination links" do
      Pagination::PER_PAGE.times do
        u = create(:rentable_unit, property: property)
        create(:tenancy, :month_to_month, rentable_unit: u, commencement_date: Date.current - 1.month)
      end

      get tenancies_url(status: "active", property_id: property.id)
      doc = Nokogiri::HTML(response.body)
      next_href = doc.at_css("nav[aria-label='Pagination'] a[rel='next']")["href"]
      expect(next_href).to include("status=active")
      expect(next_href).to include("property_id=#{property.id}")
      expect(next_href).to include("page=2")
    end
  end

  describe "GET /tenancies/new" do
    it "filters units and parties to only include the current user's" do
      other_party = create(:party, entity: other_user.default_entity, display_name: "Other Party")

      get new_tenancy_url
      expect(response).to be_successful
      expect(response.body).not_to include(other_property.address)
      expect(response.body).not_to include("Other Party")
    end

    it "preselects the rentable unit when a valid unit belonging to the user is passed" do
      vacant_unit = create(:rentable_unit, property: property, name: "Unit 101")

      get new_tenancy_url(rentable_unit_id: vacant_unit.id)
      expect(response).to be_successful
      expect(response.body).to include("value=\"#{vacant_unit.id}\" selected")
    end

    it "ignores rentable_unit_id belonging to another user" do
      get new_tenancy_url(rentable_unit_id: other_unit.id)
      expect(response).to be_successful
      expect_unit_not_offered(other_unit)
    end
  end

  describe "POST /tenancies" do
    let(:new_unit) { create(:rentable_unit, property: property) }

    it "asks for a tenant when none is chosen" do
      expect {
        post tenancies_url, params: {
          tenancy: { rentable_unit_id: new_unit.id, agreement_type: "month_to_month", commencement_date: Date.current, rent_amount: "1850.00" }
        }
      }.not_to change(Tenancy, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("At least one tenant participant is required")
    end

    it "creates a tenancy with valid attributes (HTML & JSON)" do
      expect {
        post tenancies_url, params: {
          tenancy: {
            rentable_unit_id: new_unit.id,
            agreement_type: "fixed_term",
            commencement_date: Date.current,
            termination_date: Date.current + 1.year,
            late_period_days: 5,
            party_ids: [ party.id ],
            rent_amount: "1850.00"
          }
        }
      }.to change(Tenancy, :count).by(1)
       .and change(TenancyParty, :count).by(1)
       .and change(RentTerm, :count).by(1)

      expect(response).to redirect_to(tenancy_url(Tenancy.last))

      another_unit = create(:rentable_unit, property: property)
      post tenancies_url(format: :json), params: {
        tenancy: {
          rentable_unit_id: another_unit.id,
          agreement_type: "month_to_month",
          commencement_date: Date.current,
          party_ids: [ party.id ],
          rent_amount: "1200.00"
        }
      }
      expect(response).to have_http_status(:created)

      unit4 = create(:rentable_unit, property: property)
      post tenancies_url, params: {
        tenancy: {
          rentable_unit_id: unit4.id,
          agreement_type: "month_to_month",
          commencement_date: Date.current,
          participants: [
            { party_id: party.id, role: "tenant", effective_from: Date.current }
          ],
          initial_rent: {
            amount_cents: 140_000,
            due_day: 1,
            frequency: "monthly",
            effective_from: Date.current
          }
        }
      }
      expect(response).to redirect_to(tenancy_url(Tenancy.last))

      unit5 = create(:rentable_unit, property: property)
      post tenancies_url, params: {
        tenancy: {
          rentable_unit_id: unit5.id,
          agreement_type: "month_to_month",
          commencement_date: Date.current,
          party_ids: [ party.id ],
          rent_amount_cents: 160_000
        }
      }
      expect(response).to redirect_to(tenancy_url(Tenancy.last))
    end

    context "when the tenancy is fine but its first rent isn't" do
      let(:second_tenant) { create(:party, entity: user.default_entity) }
      let(:attributes) do
        {
          rentable_unit_id: new_unit.id, agreement_type: "month_to_month", commencement_date: "2026-02-01", late_period_days: 4,
          party_ids: [ party.id, second_tenant.id ], rent_amount: "1850.00", due_day: 5, frequency: "monthly", proration_method: "thirty_day"
        }
      end

      {
        "$0 rent" => [ { rent_amount: "0" }, "Monthly rent must be greater than 0" ],
        "no rent" => [ { rent_amount: "" }, "Monthly rent can't be blank" ],
        "a due day no month has" => [ { due_day: 45 }, "Due day of month must be less than or equal to 31" ]
      }.each do |name, (change, message)|
        it "creates nothing and says why for #{name} (HTML & JSON)" do
          params = { tenancy: attributes.merge(change) }

          expect {
            post tenancies_url, params: params
            expect(response).to have_http_status(:unprocessable_content)
            expect(Nokogiri::HTML(response.body).css("[role=alert] li").map(&:text)).to eq([ message ])

            post tenancies_url(format: :json), params: params
            expect(response).to have_http_status(:unprocessable_content)
            expect(response.parsed_body).to eq("base" => [ message ])
          }.not_to change { [ Tenancy, TenancyParty, RentTerm, Charge ].map(&:count) }
        end
      end

      it "keeps everything that was filled in" do
        create(:party, entity: user.default_entity)

        post tenancies_url, params: { tenancy: attributes.merge(rent_amount: "0") }

        form = Nokogiri::HTML(response.body).at_css("form[action='#{tenancies_path}']")
        expect(form.at_css("[name=_method]")).to be_nil
        expect(form.at_css("#tenancy_rentable_unit_id option[selected]")["value"]).to eq(new_unit.id.to_s)
        expect(form.css("[name='tenancy[party_ids][]'][checked]").map { |box| box["value"].to_i }).to contain_exactly(party.id, second_tenant.id)
        expect(form.at_css("#tenancy_commencement_date")["value"]).to eq("2026-02-01")
        expect(form.at_css("#tenancy_late_period_days")["value"]).to eq("4")
        expect(form.at_css("#tenancy_rent_amount")["value"]).to eq("0")
        expect(form.at_css("#tenancy_due_day")["value"]).to eq("5")
        expect(form.at_css("#tenancy_proration_method option[selected]")["value"]).to eq("thirty_day")
      end
    end

    it "should not create tenancy with other user's unit" do
      expect {
        post tenancies_url, params: {
          tenancy: {
            rentable_unit_id: other_unit.id,
            agreement_type: "fixed_term",
            commencement_date: Date.current,
            termination_date: Date.current + 1.year,
            party_ids: [ party.id ],
            rent_amount: "1500.00"
          }
        }
      }.not_to change(Tenancy, :count)

      expect(response).to have_http_status(:not_found)
    end

    it "should not create tenancy with other user's party" do
      other_party = create(:party, entity: other_user.default_entity)

      expect {
        post tenancies_url, params: {
          tenancy: {
            rentable_unit_id: new_unit.id,
            agreement_type: "fixed_term",
            commencement_date: Date.current,
            termination_date: Date.current + 1.year,
            party_ids: [ other_party.id ],
            rent_amount: "1500.00"
          }
        }
      }.not_to change(Tenancy, :count)

      expect(response).to have_http_status(:not_found)
    end

    it "renders new on validation failure (HTML & JSON)" do
      expect {
        post tenancies_url, params: {
          tenancy: {
            rentable_unit_id: new_unit.id,
            party_ids: [ party.id ],
            agreement_type: "fixed_term",
            commencement_date: Date.current,
            termination_date: nil
          }
        }
      }.not_to change(Tenancy, :count)

      expect(response).to have_http_status(:unprocessable_content)

      post tenancies_url(format: :json), params: {
        tenancy: {
          rentable_unit_id: new_unit.id,
          party_ids: [ party.id ],
          agreement_type: "fixed_term",
          commencement_date: Date.current,
          termination_date: nil
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "handles creating tenancy with empty party_ids" do
      post tenancies_url, params: {
        tenancy: {
          rentable_unit_id: new_unit.id,
          agreement_type: "fixed_term",
          commencement_date: Date.current,
          termination_date: Date.current + 1.year,
          party_ids: [],
          rent_amount: "1500.00"
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "GET /tenancies/:id" do
    before do
      Accounting::ChartOfAccounts.ensure_for(user.default_entity)
    end

    it "renders a successful response" do
      get tenancy_url(tenancy)
      expect(response).to be_successful
    end

    it "excludes future charges from Recent Account Activity and aligns with Current Balance" do
      # 1. Past payment: $1,500 on 5 days ago
      res = Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 150_000,
        received_on: Date.current - 5.days,
        payment_method: "check"
      )
      expect(res).to be_success

      # 2. Future charge: $1,500 on 10 days in the future
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 150_000,
        charge_date: Date.current + 10.days,
        description: "Future Month Rent"
      )

      get tenancy_url(tenancy)
      expect(response).to be_successful

      # Balance section shows credit from the past payment (excludes future charge)
      expect(response.body).to include("tenancy_balance")
      expect(response.body).to include("credit")

      # Activity section includes past payment, does not include future rent
      expect(response.body).to include("tenancy_activity")
      expect(response.body).to include("Payment")
      expect(response.body).not_to include("Future Month Rent")
    end

    it "distinguishes charge waivers from corrections in Recent Account Activity" do
      charge_res = Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "late_fee",
        amount_cents: 5_000,
        charge_date: Date.current - 2.days,
        description: "Late Fee"
      )
      charge = charge_res.value!.data[:charge]

      Charges::VoidService.call(charge: charge, occurred_on: Date.current)

      get tenancy_url(tenancy)
      expect(response).to be_successful
      expect(response.body).to include("Waiver")
    end
  end

  describe "GET /tenancies/:id/edit" do
    it "renders a successful response" do
      get edit_tenancy_url(tenancy)
      expect(response).to be_successful
    end
  end

  describe "PATCH /tenancies/:id" do
    it "updates the tenancy and redirects (HTML & JSON)" do
      patch tenancy_url(tenancy), params: { tenancy: { late_period_days: 10 } }
      expect(response).to redirect_to(tenancy_url(tenancy))
      expect(tenancy.reload.late_period_days).to eq(10)

      patch tenancy_url(tenancy, format: :json), params: { tenancy: { late_period_days: 15 } }
      expect(response).to have_http_status(:ok)
    end

    it "renders edit on validation failure (HTML & JSON)" do
      patch tenancy_url(tenancy), params: { tenancy: { termination_date: Date.current - 1.month } }
      expect(response).to have_http_status(:unprocessable_content)

      patch tenancy_url(tenancy, format: :json), params: { tenancy: { termination_date: Date.current - 1.month } }
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "DELETE /tenancies/:id" do
    it "destroys a pristine tenancy and redirects (HTML & JSON)" do
      expect {
        delete tenancy_url(tenancy)
      }.to change(Tenancy, :count).by(-1)

      expect(response).to redirect_to(tenancies_url)

      second_unit = create(:rentable_unit, property: property, name: "Second Unit")
      second_tenancy = create(:tenancy, rentable_unit: second_unit)
      delete tenancy_url(second_tenancy, format: :json)
      expect(response).to have_http_status(:no_content)
    end

    it "prevents deleting a tenancy with financial history (HTML & JSON)" do
      create(:receipt, tenancy: tenancy, amount_cents: 150_000, received_on: Date.current)

      expect {
        delete tenancy_url(tenancy)
      }.not_to change(Tenancy, :count)

      expect(response).to redirect_to(tenancy_url(tenancy))
      follow_redirect!
      expect(response.body).to include("Cannot delete record because dependent receipts exist")

      delete tenancy_url(tenancy, format: :json)
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "GET /tenancies/:id/statement" do
    before do
      Accounting::ChartOfAccounts.ensure_for(user.default_entity)
    end

    it "renders the running account statement" do
      res = Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 150_000,
        charge_date: Date.current
      )
      expect(res).to be_success

      get statement_tenancy_path(tenancy)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Tenant account statement")
      expect(statement_summary).to eq(
        "Previous balance, before Jan 1, #{Date.current.year}" => "Settled",
        "Charges" => "$1,500.00",
        "Payments and credits" => "$0.00",
        "Balance on Dec 31, #{Date.current.year}" => "$1,500.00 due"
      )
      expect(response.body).to include("Rent")
      expect(response.body).to include("$1,500.00")
      expect(response.body).to include("Custom range")
    end

    it "sums up a date range from the previous balance to the closing one" do
      earlier = create(:tenancy, :month_to_month, rentable_unit: create(:rentable_unit, property: property), commencement_date: Date.new(2025, 1, 1))
      [ Date.new(2025, 12, 1), Date.new(2026, 1, 1) ].each do |date|
        Charges::CreateService.call(tenancy: earlier, charge_kind: "other", amount_cents: 150_000, charge_date: date, description: "Fee").value!
      end
      Receipts::CreateService.call(
        tenancy: earlier, payer_party: party, amount_cents: 200_000, received_on: Date.new(2026, 1, 5), payment_method: "check"
      ).value!

      get statement_tenancy_path(earlier, from: "2026-01-01", through: "2026-12-31")
      expect(response).to have_http_status(:ok)
      expect(statement_summary).to eq(
        "Previous balance, before Jan 1, 2026" => "$1,500.00 due",
        "Charges" => "$1,500.00",
        "Payments and credits" => "\u2212$2,000.00",
        "Balance on Dec 31, 2026" => "$1,000.00 due"
      )
    end

    it "shows a bad date range once, in the page, and leaves the balance cards out" do
      get statement_tenancy_path(tenancy, from: "2026-12-31", through: "2026-01-01")
      expect(response).to have_http_status(:ok)

      doc = Nokogiri::HTML(response.body)
      expect(doc.css("#flash-messages [role='alert']")).to be_empty
      alerts = doc.css("main [role='alert']")
      expect(alerts.map { |alert| alert.text.strip }).to eq([ "From date cannot be after through date. Change the dates above to see a statement." ])
      expect(doc.css("main button[disabled]").map { |button| button["aria-describedby"] }).to eq([ alerts.first["id"] ] * 2)
      expect(doc.css("#statement-summary-heading")).to be_empty
      expect(response.body).not_to include("Balance on")
      expect(response.body).not_to include("Settled")
    end

    it "accurately labels credit balances and does not display '(Owed)' on overpayment" do
      party = create(:party, entity: user.default_entity)
      # Rent $1,500
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 150_000,
        charge_date: Date.current
      )
      # Payment $1,600 -> $100 credit
      Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 160_000,
        received_on: Date.current,
        payment_method: "check"
      )

      get statement_tenancy_path(tenancy)
      expect(response).to have_http_status(:ok)
      expect(statement_summary.to_a.last).to eq([ "Balance on Dec 31, #{Date.current.year}", "$100.00 credit" ])
      expect(response.body).not_to include("(Owed)")
    end

    it "renders all tenancy financial activity including security deposit transactions when view=all" do
      party = create(:party, entity: user.default_entity)
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 150_000,
        charge_date: Date.current,
        description: "Monthly Rent"
      )
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit,
        amount_cents: 100_000,
        occurred_on: Date.current,
        party: party,
        memo: "Holding Deposit"
      )

      # 1. Receivable Statement: includes rent, excludes the deposit
      get statement_tenancy_path(tenancy)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Monthly Rent")
      expect(response.body).not_to include("Holding Deposit")

      # 2. All Financial Activity: includes both rent and the deposit
      get statement_tenancy_path(tenancy, view: "all")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Monthly Rent")
      expect(response.body).to include("Holding Deposit")
      expect(response.body).to include("Security deposit received")
    end

    it "offers both downloads in the page header, carrying the period" do
      get statement_tenancy_path(tenancy)

      expect(response.body).to include("Download PDF")
      expect(response.body).to include("Download CSV")
      expect(response.body).to include(statement_tenancy_path(tenancy, format: :pdf, year: Date.current.year))
      expect(response.body).to include(statement_tenancy_path(tenancy, format: :csv, year: Date.current.year))

      get statement_tenancy_path(tenancy, view: "all")

      expect(response.body).to include(
        CGI.escapeHTML(statement_tenancy_path(tenancy, format: :pdf, view: "all", year: Date.current.year))
      )
    end

    it "downloads the statement as a PDF" do
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 150_000,
        charge_date: Date.current
      )

      get statement_tenancy_path(tenancy, format: :pdf)

      expect(response).to be_successful
      expect(response.content_type).to eq("application/pdf")
      expect(response.body).to start_with("%PDF-")
      expect(response.headers["Content-Disposition"]).to include("tenant-account-statement")
    end

    it "downloads all activity as a CSV when that is the view on the page" do
      create(:security_deposit, tenancy: tenancy).then do |deposit|
        SecurityDepositTransactions::ReceiveService.call(
          security_deposit: deposit, party: party, amount_cents: 100_000, occurred_on: Date.current
        ).value!
      end

      get statement_tenancy_path(tenancy, format: :csv, view: "all")

      expect(response).to be_successful
      expect(response.body).to include("Security deposit received")
      expect(response.headers["Content-Disposition"]).to include("tenancy-financial-activity")
    end

    it "downloads the statement as a CSV naming the tenancy, the period, and the balances" do
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 150_000,
        charge_date: Date.current
      )

      get statement_tenancy_path(tenancy, format: :csv)

      expect(response).to be_successful
      expect(response.content_type).to start_with("text/csv")
      expect(response.body).to include("Tenant account statement")
      expect(response.body).to include(party.display_name)
      expect(response.body).to include("Calendar year #{Date.current.year}")
      expect(response.body).to include("Payments and credits")
      expect(response.body).to include("$1,500.00")
    end

    it "exports the all-activity view when that is the view being shown" do
      get statement_tenancy_path(tenancy, view: "all", format: :pdf)

      expect(response).to be_successful
      expect(response.headers["Content-Disposition"]).to include("tenancy-financial-activity")
    end

    it "names a custom period in the download filename" do
      get statement_tenancy_path(tenancy, from: "2026-02-01", through: "2026-03-31", format: :csv)

      expect(response).to be_successful
      expect(response.headers["Content-Disposition"]).to include("2026-02-01-to-2026-03-31")
      expect(response.body).to include("Feb 1, 2026 through Mar 31, 2026")
    end

    it "names an open-ended period in the download filename" do
      get statement_tenancy_path(tenancy, through: "2026-03-31", format: :csv)

      expect(response).to be_successful
      expect(response.headers["Content-Disposition"]).to include("opening-to-2026-03-31")
    end

    it "refuses to export a range it cannot report on and says why" do
      get statement_tenancy_path(tenancy, from: "2026-12-31", through: "2026-01-01", format: :pdf)

      expect(response).to redirect_to(statement_tenancy_path(tenancy))
      follow_redirect!
      expect(response.body).to include("Unable to generate financial report")

      get statement_tenancy_path(tenancy, from: "2026-12-31", through: "2026-01-01", format: :csv)
      expect(response).to redirect_to(statement_tenancy_path(tenancy))
    end

    it "disables the downloads while the range is impossible" do
      get statement_tenancy_path(tenancy, from: "2026-12-31", through: "2026-01-01")

      expect(response.body).to include("Download PDF")
      expect(response.body).to include("aria-disabled=\"true\"")
      expect(response.body).not_to include(statement_tenancy_path(tenancy, format: :pdf))
    end

    it "returns 404 when exporting another user's tenancy" do
      other_tenancy = create(:tenancy, rentable_unit: other_unit)

      get statement_tenancy_path(other_tenancy, format: :pdf)

      expect(response).to have_http_status(:not_found)
    end
  end
end
