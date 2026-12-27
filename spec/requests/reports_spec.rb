require "rails_helper"

RSpec.describe "Reports", type: :request do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }

  describe "GET /reports" do
    context "when authenticated" do
      before do
        sign_in_as(user)
      end

      it "returns a successful response and lists properties for Schedule E" do
        property_unconfigured = create(:property, entity: user.default_entity, address: "777 Tax Way")
        property_configured = create(:property, entity: user.default_entity, address: "999 Ready Way")
        create(
          :property_tax_profile,
          property: property_configured,
          tax_year: Date.current.year - 1,
          schedule_e_property_type: "single_family_residence"
        )
        other_property = create(:property, entity: other_user.default_entity, address: "888 Other Way")

        get reports_url
        expect(response).to be_successful
        expect(response.body).to include("Reports")
        expect(response.body).to include("777 Tax Way")
        expect(response.body).to include("Needs tax profile")
        expect(response.body).to include(new_property_tax_profile_path(property_unconfigured, tax_year: Date.current.year - 1))
        expect(response.body).to include("999 Ready Way")
        expect(response.body).to include(schedule_e_property_path(property_configured, year: Date.current.year - 1))
        expect(response.body).not_to include("888 Other Way")
      end

      it "groups the properties that need work above the ready ones" do
        previous_year = Date.current.year - 1
        create(:property, entity: user.default_entity, address: "999 Zebra Way")
        create(:property, entity: user.default_entity, address: "888 Yak St")
        property_ready = create(:property, entity: user.default_entity, address: "111 Ready Ave")
        create(
          :property_tax_profile,
          property: property_ready,
          tax_year: previous_year,
          schedule_e_property_type: "single_family_residence"
        )

        get reports_url
        expect(response).to be_successful

        body = response.body
        expect(body).to include("Needs work")
        expect(body).to include("2<span class=\"sr-only\"> properties need work</span>")

        work_heading = body.index("reports-work-heading")
        ready_heading = body.index("reports-ready-heading")
        expect(work_heading).to be < body.index("888 Yak St")
        expect(body.index("888 Yak St")).to be < body.index("999 Zebra Way")
        expect(body.index("999 Zebra Way")).to be < ready_heading
        expect(ready_heading).to be < body.index("111 Ready Ave")
      end

      it "renders empty state when user has no properties" do
        get reports_url
        expect(response).to be_successful
        expect(response.body).to include("No properties found")
      end

      it "falls back gracefully to previous year when given an invalid year parameter" do
        create(:property, entity: user.default_entity, address: "101 Maple St")
        previous_year = Date.current.year - 1

        # Non-numeric string
        get reports_url, params: { year: "invalid" }
        expect(response).to be_successful
        expect(response.body).to include("selected=\"selected\" value=\"#{previous_year}\"")

        # Out-of-range year
        get reports_url, params: { year: "99999" }
        expect(response).to be_successful
        expect(response.body).to include("selected=\"selected\" value=\"#{previous_year}\"")

        # Distant past
        get reports_url, params: { year: "1800" }
        expect(response).to be_successful
        expect(response.body).to include("selected=\"selected\" value=\"#{previous_year}\"")
      end

      it "renders status rows for a valid explicit year parameter" do
        property = create(:property, entity: user.default_entity, address: "202 Pine St")
        create(:property_tax_profile, property: property, tax_year: 2024, schedule_e_property_type: "single_family_residence")

        get reports_url, params: { year: 2024 }
        expect(response).to be_successful
        expect(response.body).to include("selected=\"selected\" value=\"2024\"")
        expect(response.body).to include("202 Pine St")
        expect(response.body).to include("Ready")
        expect(response.body).to include("No properties need work for 2024.")
      end
    end

    context "when unauthenticated" do
      it "redirects to the login page" do
        get reports_url
        expect(response).to redirect_to(new_session_path)
      end
    end
  end

  describe "GET /reports/schedule_e_pdf" do
    before { sign_in_as(user) }

    it "downloads portfolio Schedule E PDF when all properties are ready and rejects when unready, empty, or invalid" do
      get reports_schedule_e_pdf_url(year: 2025)
      expect(response).to redirect_to(reports_path(year: 2025))
      follow_redirect!
      expect(response.body).to include("Add at least one property")

      prop_a = create(:property, entity: user.default_entity, address: "100 Alpha St")
      prop_b = create(:property, entity: user.default_entity, address: "200 Beta Ave")
      create(:property_tax_profile, property: prop_a, tax_year: 2025, schedule_e_property_type: "single_family_residence", fair_rental_days: 365)

      # Needs work when prop_b lacks tax profile
      get reports_schedule_e_pdf_url(year: 2025)
      expect(response).to redirect_to(reports_path(year: 2025))
      follow_redirect!
      expect(response.body).to include("All properties must be ready for 2025")

      # Invalid year redirects safely
      get reports_schedule_e_pdf_url(year: "bad")
      expect(response).to redirect_to(reports_path(year: Date.current.year - 1))

      # Missing template year (2090) rescues TemplateMissingError cleanly once configured
      create(:property_tax_profile, property: prop_a, tax_year: 2090, schedule_e_property_type: "single_family_residence")
      create(:property_tax_profile, property: prop_b, tax_year: 2090, schedule_e_property_type: "commercial")
      get reports_schedule_e_pdf_url(year: 2090)
      expect(response).to redirect_to(reports_path(year: 2090))

      # Configure prop_b for 2025 -> both ready -> button rendered and PDF downloads cleanly
      create(:property_tax_profile, property: prop_b, tax_year: 2025, schedule_e_property_type: "commercial", fair_rental_days: 300, personal_use_days: 10)
      get reports_url(year: 2025)
      expect(response.body).to include("Download Portfolio Schedule E PDF")

      get reports_schedule_e_pdf_url(year: 2025)
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/pdf")
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.body).to start_with("%PDF")
    end
  end
end
