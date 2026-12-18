require "rails_helper"

RSpec.describe "Active Record encryption configuration" do
  it "does not hardcode encryption keys in config/application.rb" do
    application_config = Rails.root.join("config/application.rb").read

    expect(application_config).not_to include("active_record.encryption")
    expect(application_config).not_to include("Y0QmkDuj0fMrjh9Q6NFmMgTo1TSb0lzV")
    expect(Rails.application.config.active_record.encryption.primary_key).not_to eq("Y0QmkDuj0fMrjh9Q6NFmMgTo1TSb0lzV")
  end
end
