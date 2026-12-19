require "rails_helper"

RSpec.describe "Settings", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:entity) { user.default_entity }

  before do
    sign_in_as(user)
  end

  describe "GET /e/:entity_id/settings" do
    it "renders the entity settings page" do
      get settings_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Settings")
      expect(response.body).to include(entity.name)
      expect(response.body).to include("Time zone")
    end

    it "preserves and selects an IANA time zone option" do
      entity.update!(timezone: "America/Los_Angeles")

      get settings_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('<option selected="selected" value="America/Los_Angeles">')
    end

    it "preserves and selects an unmapped IANA time zone option" do
      entity.update!(timezone: "America/Boise")

      get settings_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('<option selected="selected" value="America/Boise">')
    end

    it "selects a standard Rails time zone once without duplicating options" do
      entity.update!(timezone: "Pacific Time (US & Canada)")

      get settings_path

      expect(response).to have_http_status(:ok)
      expect(response.body.scan('value="Pacific Time (US &amp; Canada)"').size).to eq(1)
      expect(response.body).to include('<option selected="selected" value="Pacific Time (US &amp; Canada)">')
    end
  end

  describe "PATCH /e/:entity_id/settings" do
    it "updates the current entity's timezone" do
      patch settings_path, params: { entity: { timezone: "Pacific Time (US & Canada)" } }

      expect(response).to redirect_to(settings_path)
      expect(response).to have_http_status(:see_other)
      expect(entity.reload.timezone).to eq("Pacific Time (US & Canada)")
    end

    it "returns unprocessable_content for an invalid timezone without rendering it as an option" do
      patch settings_path, params: { entity: { timezone: "Invalid/Zone" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("is not a recognized time zone")
      expect(response.body).not_to include('value="Invalid/Zone"')
      expect(entity.reload.timezone).to eq("UTC")
    end
  end

  describe "request time zone handling" do
    it "executes authenticated requests inside the current entity's configured time zone" do
      entity.update!(timezone: "America/Los_Angeles")
      observed_date = nil
      observed_zone = nil

      allow(Dashboards::OverviewQuery).to receive(:call).and_wrap_original do |method, **kwargs|
        observed_date = Date.current
        observed_zone = Time.zone.name
        method.call(**kwargs)
      end

      travel_to Time.utc(2026, 1, 1, 1, 0, 0) do
        get dashboard_path
      end

      expect(response).to have_http_status(:ok)
      expect(observed_zone).to eq("America/Los_Angeles")
      expect(observed_date).to eq(Date.new(2025, 12, 31))
    end
  end
end
