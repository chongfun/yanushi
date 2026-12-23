require "rails_helper"

# Pages that list a tenancy's participants or a property's assets must not run
# more queries as those lists grow.
RSpec.describe "Constant query counts", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:property) { create(:property, entity: entity) }
  let(:tenancy) { create(:tenancy, rentable_unit: create(:rentable_unit, property: property)) }

  before { sign_in_as(user) }

  def query_count(path)
    count = 0
    counter = ->(_name, _started, _finished, _id, data) {
      count += 1 unless data[:cached] || data[:name] == "SCHEMA" || data[:sql].match?(/\A\s*(SAVEPOINT|RELEASE|ROLLBACK|COMMIT|BEGIN)/i)
    }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get path }
    expect(response).to have_http_status(:ok)
    count
  end

  def expect_constant_queries(path)
    get path # warm up
    baseline = query_count(path)
    yield
    expect(query_count(path)).to eq(baseline)
  end

  def add_tenant
    create(:tenancy_party, tenancy: tenancy, party: create(:party, entity: entity))
  end

  def add_asset
    result = CapitalAssets::CreateService.call(
      property: property,
      description: "Refrigerator",
      asset_class: "appliance_equipment",
      placed_in_service_on: Date.new(Date.current.year - 1, 1, 10),
      cost: "1000.00"
    )
    asset = result.value!.data[:capital_asset]
    entry = DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: Date.current.year - 1, amount_cents: 20_000)
    expect(entry).to be_success
    asset
  end

  describe "pages with the tenancy header" do
    let(:deposit) { create(:security_deposit, tenancy: tenancy) }

    before { add_tenant }

    it "keeps the charge page constant" do
      charge = Charges::CreateFeeService.call(
        tenancy: tenancy, charge_kind: "late_fee", amount_cents: 5_000,
        charge_date: Date.current, due_on: Date.current
      ).value!.data[:charge]

      expect_constant_queries(charge_path(charge)) { 3.times { add_tenant } }
    end

    it "keeps the security deposit page constant" do
      deposit
      expect_constant_queries(tenancy_security_deposit_path(tenancy)) { 3.times { add_tenant } }
    end

    it "keeps the deposit transaction pages constant" do
      transaction = SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit, party: tenancy.parties.first, amount_cents: 10_000, occurred_on: Date.current
      ).value!.data[:transaction]

      expect_constant_queries(security_deposit_transaction_path(transaction)) { 3.times { add_tenant } }
      expect_constant_queries(correction_security_deposit_transaction_path(transaction)) { 3.times { add_tenant } }
    end

    it "keeps the new rent term page constant" do
      expect_constant_queries(new_tenancy_rent_term_path(tenancy)) { 3.times { add_tenant } }
    end
  end

  it "keeps the property tax page constant and shows each asset's remaining basis" do
    add_asset

    expect_constant_queries(property_tax_path(property)) { 3.times { add_asset } }
    expect(response.body.scan("$800.00").size).to be >= 4
  end
end
