require "rails_helper"

RSpec.describe "Bug probes", type: :request do
  let(:user) { create(:user) }
  let(:tenancy) { create(:tenancy, rentable_unit: create(:rentable_unit, property: create(:property, entity: user.default_entity)), commencement_date: Date.new(2025, 1, 1), termination_date: nil, agreement_type: "month_to_month") }

  it "deposit conflict" do
    sign_in_as(user)
    create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
    post tenancy_security_deposit_path(tenancy), params: { security_deposit: { required_amount: "2000.00", due_on: "2025-01-01" } }
    warn "\nPROBE deposit conflict: #{response.status} says_why=#{response.body.include?("already exists")} form=#{response.body.include?("Set up security deposit")} text=#{Nokogiri::HTML(response.body).text.squish[0, 200]}\n"
  end
end
