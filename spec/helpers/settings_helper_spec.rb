require "rails_helper"

RSpec.describe SettingsHelper, type: :helper do
  describe "#settings_time_zone_options" do
    it "selects a standard US time zone" do
      html = helper.settings_time_zone_options("Pacific Time (US & Canada)")
      expect(html).to include('<option selected="selected" value="Pacific Time (US &amp; Canada)">')
    end

    it "selects a non-US standard time zone" do
      html = helper.settings_time_zone_options("Tokyo")
      expect(html).to include('<option selected="selected" value="Tokyo">')
    end

    it "prepends and selects a valid IANA time zone not in standard ActiveSupport names" do
      html = helper.settings_time_zone_options("America/New_York")
      expect(html).to include('selected="selected" value="America/New_York"')
      expect(html).to include(") America/New_York</option>")
    end

    it "does not mark any option selected when blank or nil" do
      html = helper.settings_time_zone_options(nil)
      expect(html).not_to include('selected="selected"')
      expect(html).to include("Pacific Time (US &amp; Canada)")
    end

    it "ignores an invalid time zone string without adding a custom option" do
      html = helper.settings_time_zone_options("Invalid/Zone")
      expect(html).not_to include("Invalid/Zone")
      expect(html).not_to include('selected="selected"')
    end
  end
end
