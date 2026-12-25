require "rails_helper"

# A correction that fails to save shows what was typed, and the rest of the
# page still describes the original.
RSpec.describe "Typed values on a failed correction", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:savings) { create(:account, :operating_cash, entity: entity, name: "Savings") }

  before { sign_in_as(user) }

  def failed_page
    expect(response).to have_http_status(:unprocessable_content)
    Nokogiri::HTML(response.body)
  end

  # What each field holds, by its name inside the brackets.
  def values_in(doc, scope)
    doc.css("form [name^='#{scope}[']").to_h do |field|
      value = field.name == "select" ? field.at_css("option[selected]")&.[]("value") : field["value"]
      [ field["name"][/\[(\w+)\]/, 1].to_sym, value.to_s ]
    end
  end

  describe "a capital asset" do
    let(:asset) do
      CapitalAssets::CreateService.call(
        property: property, description: "Water heater", asset_class: "appliance_equipment",
        placed_in_service_on: Date.new(2026, 2, 1), cost: "800.00", land_basis: "10.00",
        payment_account: entity.default_operating_account, vendor_name: "Plumb Co", external_reference: "INV-1"
      ).value!.data[:capital_asset]
    end
    let(:typed) do
      {
        description: "Tankless heater", asset_class: "furniture_fixtures", rentable_unit_id: unit.id.to_s,
        cost: "1,250.5", land_basis: "2000", recovery_years: "6.5", placed_in_service_on: "2026-03-04",
        payment_account_id: savings.id.to_s, vendor_name: "Heat Co", external_reference: "INV-2"
      }
    end

    def correct_with(**fields)
      post correct_property_capital_asset_path(property, asset), params: { capital_asset: fields }
      failed_page
    end

    it "starts from the original's values" do
      get correction_property_capital_asset_path(property, asset)

      expect(values_in(Nokogiri::HTML(response.body), "capital_asset")).to eq(
        description: "Water heater", asset_class: "appliance_equipment", rentable_unit_id: "",
        cost: "800.00", land_basis: "10.00", recovery_years: "5", placed_in_service_on: "2026-02-01",
        payment_account_id: entity.default_operating_account.id.to_s, vendor_name: "Plumb Co", external_reference: "INV-1"
      )
    end

    it "keeps every field as typed and still names the original" do
      doc = correct_with(**typed)

      expect(doc.at_css("#ca-land-error").text).to eq("Land basis cannot exceed total cost basis")
      expect(values_in(doc, "capital_asset")).to eq(typed)
      expect(doc.at_css("form[action='#{correct_property_capital_asset_path(property, asset)}']")).to be_present
      expect(doc.at_css("a[href='#{property_capital_asset_path(property, asset)}']").text).to eq("Water heater")
    end

    it "keeps an amount it can't read, and leaves a cleared field empty" do
      doc = correct_with(**typed, cost: "about 900", recovery_years: "", vendor_name: "")

      expect(doc.at_css("#ca-cost-error").text).to eq("Cost basis must be greater than zero")
      expect(values_in(doc, "capital_asset")).to include(cost: "about 900", recovery_years: "", vendor_name: "")
    end

    it "empties a date it can't read, and doesn't bring the original's back" do
      doc = correct_with(**typed, placed_in_service_on: "someday")

      expect(doc.at_css("#ca-placed-error").text).to eq("Placed-in-service date must be valid")
      expect(values_in(doc, "capital_asset")).to include(placed_in_service_on: "")
    end

    it "shows the original's value for a field the request leaves out" do
      expect(values_in(correct_with(cost: "0"), "capital_asset")).to include(cost: "0", land_basis: "10.00", vendor_name: "Plumb Co")
    end

    it "keeps the amounts and the unit when a new asset can't be recorded" do
      post property_capital_assets_path(property), params: { capital_asset: typed }

      expect(values_in(failed_page, "capital_asset")).to eq(typed)
    end
  end

  describe "a deposit transaction" do
    let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1)) }
    let(:deposit) { create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000) }
    let(:payer) { create(:party, entity: entity, display_name: "Alice Walker") }
    let(:other_payer) { create(:party, entity: entity, display_name: "Ben Ito") }
    let(:received) do
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit, party: payer, occurred_on: Date.new(2026, 2, 10), amount: "300.00",
        memo: "First half", external_reference: "CHK-1"
      ).value!.data[:transaction]
    end
    let(:typed) do
      {
        amount: "450.5", occurred_on: 1.week.from_now.to_date.iso8601, party_id: other_payer.id.to_s,
        payment_account_id: savings.id.to_s, external_reference: "CHK-2", memo: "Both halves"
      }
    end

    def correct_with(transaction, **fields)
      post correct_security_deposit_transaction_path(transaction), params: { security_deposit_transaction: fields }
      failed_page
    end

    it "starts from the original's values" do
      get correction_security_deposit_transaction_path(received)

      expect(values_in(Nokogiri::HTML(response.body), "security_deposit_transaction")).to eq(
        amount: "300.00", occurred_on: "2026-02-10", party_id: payer.id.to_s,
        payment_account_id: received.payment_account_id.to_s, external_reference: "CHK-1", memo: "First half"
      )
    end

    it "keeps every field as typed and still describes the original" do
      doc = correct_with(received, **typed)

      expect(doc.at_css("#security_deposit_transaction_occurred_on-error").text).to eq("Date cannot be in the future")
      expect(values_in(doc, "security_deposit_transaction")).to eq(typed)
      expect(doc.at_css("form[action='#{correct_security_deposit_transaction_path(received)}']")).to be_present
      expect(doc.at_css("a[href='#{security_deposit_transaction_path(received)}']").text).to eq("Cancel")
      expect(doc.text).to include("Correct deposit received", "reverses its journal entry as of Feb 10, 2026")
    end

    it "keeps an amount it can't read, and leaves a cleared field empty" do
      doc = correct_with(received, **typed, amount: "about 400", memo: "")

      expect(doc.at_css("#security_deposit_transaction_amount-error").text).to eq("Amount must be greater than zero")
      expect(values_in(doc, "security_deposit_transaction")).to include(amount: "about 400", memo: "")
      # A browser empties a number field that holds anything else.
      expect(doc.at_css("#security_deposit_transaction_amount")["type"]).to eq("text")
    end

    it "empties a date it can't read, and doesn't bring the original's back" do
      doc = correct_with(received, **typed, occurred_on: "someday")

      expect(doc.at_css("#security_deposit_transaction_occurred_on-error").text).to eq("Date is invalid")
      expect(values_in(doc, "security_deposit_transaction")).to include(occurred_on: "")
    end

    it "keeps the charge picked for a deduction" do
      received
      charges = [ "Broken window", "Cleaning" ].map do |description|
        Charges::CreateService.call(
          tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, description: description,
          charge_date: Date.new(2026, 3, 1), due_on: Date.new(2026, 3, 1)
        ).value!.data[:charge]
      end
      applied = SecurityDepositTransactions::ApplyService.call(
        security_deposit: deposit, charge: charges.first, amount_cents: 5_000, occurred_on: Date.new(2026, 3, 2)
      ).value!.data[:transaction]

      doc = correct_with(applied, amount: "150.00", occurred_on: "2026-03-02", charge_id: charges.last.id)

      expect(doc.at_css("#security_deposit_transaction_amount-error").text).to include("exceeds remaining capacity")
      expect(values_in(doc, "security_deposit_transaction")).to include(amount: "150.00", charge_id: charges.last.id.to_s)
      expect(doc.text).to include("Correct deposit applied")
    end
  end

  it "keeps a transfer amount it can't read" do
    transfer = Transfers::CreateService.call(
      entity: entity, from_account: entity.default_operating_account, to_account: savings, amount: "75.00", occurred_on: Date.new(2026, 2, 1)
    ).value!.data[:transfer]

    post correct_transfer_path(transfer), params: {
      transfer: { from_account_id: transfer.from_account_id, to_account_id: savings.id, amount: "about 80", occurred_on: "2026-02-02" }
    }

    expect(values_in(failed_page, "transfer")).to include(amount: "about 80", occurred_on: "2026-02-02")
  end

  # The forms have no reversal date, so the message names only what can be done.
  describe "when the original is in closed books" do
    let(:reason) { "Accounting period is closed through 2026-01-31. Reopen the period to void or correct entries dated on or before that date." }
    let(:asset) do
      CapitalAssets::CreateService.call(
        property: property, description: "Water heater", asset_class: "appliance_equipment",
        placed_in_service_on: Date.new(2026, 1, 15), cost: "800.00", payment_account: entity.default_operating_account
      ).value!.data[:capital_asset]
    end

    before do
      asset
      entity.update!(books_closed_through: Date.new(2026, 1, 31))
    end

    it "asks to reopen the period, marks no field and keeps the new date" do
      post correct_property_capital_asset_path(property, asset), params: { capital_asset: { placed_in_service_on: "2026-02-10" } }

      doc = failed_page
      expect(doc.css("form [role='alert'] li").map(&:text)).to eq([ reason ])
      expect(doc.css("[aria-invalid='true']")).to be_empty
      expect(doc.at_css("#ca-placed")["value"]).to eq("2026-02-10")
    end

    it "asks for the same on a void" do
      post void_property_capital_asset_path(property, asset)

      expect(flash[:alert]).to eq(reason)
    end
  end
end
