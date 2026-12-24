require "rails_helper"

# A form that fails to save names the problem in its summary, marks the field
# the problem is about and prints the message under that field.
RSpec.describe "Failed form fields", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1)) }
  let(:party) { create(:party, entity: entity, display_name: "Alice Walker") }

  before { sign_in_as(user) }

  def failed_page
    expect(response).to have_http_status(:unprocessable_content)
    expect(flash[:alert]).to be_nil
    Nokogiri::HTML(response.body)
  end

  def summary_of(doc)
    doc.at_css("form [role='alert']").at_css("div").children.first.text.strip
  end

  def messages_of(doc)
    doc.css("form [role='alert'] li").map(&:text)
  end

  # Returns the message printed under the field, and fails unless the field
  # is marked invalid and points at that message.
  def message_under(doc, field_id)
    field = doc.at_css("##{field_id}")
    expect(field["aria-invalid"]).to eq("true")
    expect(field["class"]).to include("yn-field-invalid")
    expect(field["aria-describedby"].split).to include("#{field_id}-error")
    doc.at_css("##{field_id}-error.yn-error-text").text
  end

  it "marks a field that fails a model validation" do
    post properties_path, params: { property: { address: "", asset_type: Property::ASSET_TYPES.first } }

    doc = failed_page
    expect(summary_of(doc)).to eq("Property couldn't be saved. 1 field needs a fix.")
    expect(messages_of(doc)).to eq([ "Address can't be blank" ])
    expect(message_under(doc, "property_address")).to eq("can't be blank")
    expect(doc.css(".field_with_errors")).to be_empty
    expect(doc.css("[aria-invalid='true']").size).to eq(1)
  end

  it "takes focus from the summary's own controller" do
    post properties_path, params: { property: { address: "", asset_type: Property::ASSET_TYPES.first } }

    summary = failed_page.at_css("form [role='alert']")
    expect(summary["tabindex"]).to eq("-1")
    expect(summary["data-controller"]).to eq("form-errors")
  end

  it "puts a transfer service error on the date field" do
    post transfers_path, params: { transfer: { amount: "25.00", occurred_on: "" } }

    doc = failed_page
    expect(summary_of(doc)).to eq("Transfer couldn't be recorded. 1 field needs a fix.")
    expect(messages_of(doc)).to eq([ "Transfer date is required" ])
    expect(message_under(doc, "transfer_occurred_on")).to eq("Transfer date is required")
  end

  it "puts a transfer service error on the amount field, inside its money wrapper" do
    post transfers_path, params: { transfer: { amount: "0", occurred_on: "2026-03-01" } }

    doc = failed_page
    expect(message_under(doc, "transfer_amount")).to eq("Amount must be greater than zero")
    expect(doc.at_css(".yn-money > #transfer_amount")).to be_present
  end

  it "marks the capital asset cost field, which the form builds without the form builder" do
    post property_capital_assets_path(property), params: {
      capital_asset: { description: "New roof", asset_class: "appliance_equipment", cost: "0", placed_in_service_on: "2025-05-01" }
    }

    doc = failed_page
    expect(summary_of(doc)).to eq("Asset couldn't be recorded. 1 field needs a fix.")
    expect(message_under(doc, "ca-cost")).to eq("Cost basis must be greater than zero")
  end

  it "labels the capital asset description field with the word its error uses" do
    post property_capital_assets_path(property), params: {
      capital_asset: { description: "", asset_class: "appliance_equipment", cost: "100", placed_in_service_on: "2025-05-01" }
    }

    doc = failed_page
    expect(doc.at_css("label[for='ca-description']").text).to eq("Description")
    expect(message_under(doc, "ca-description")).to eq("Description is required")
    expect(doc.at_css("#ca-description")["aria-describedby"].split).to include("ca-description-hint")
  end

  it "puts a rent change service error on the effective date" do
    create(:rent_term, tenancy: tenancy, amount_cents: 200_000, effective_from: tenancy.commencement_date, due_day: 1)

    post tenancy_rent_terms_path(tenancy), params: { rent_term: { amount: "2100.00", effective_from: "", due_day: 1, frequency: "monthly" } }

    doc = failed_page
    expect(summary_of(doc)).to eq("Rent couldn't be changed. 1 field needs a fix.")
    expect(doc.at_css("#rent-term-from")["aria-invalid"]).to eq("true")
    expect(doc.at_css("#rent-term-from-error").text).to eq("Effective from date is required")
  end

  it "puts a reimbursement service error on the amount field" do
    expense = create(:expense, :posted, property: property, amount_cents: 30_000)

    post expense_reimbursements_path(expense), params: {
      charge: { tenancy_id: tenancy.id, amount: "0", charge_date: Date.current, due_on: Date.current, description: "Water bill" }
    }

    doc = failed_page
    expect(summary_of(doc)).to eq("Reimbursement couldn't be saved. 1 field needs a fix.")
    expect(doc.at_css("#reimbursement-amount")["aria-invalid"]).to eq("true")
    expect(doc.at_css("#reimbursement-amount-error").text).to eq("Reimbursement amount must be greater than zero")
  end

  it "shows an opening balance error in the form, in the words of the field's label" do
    cash = entity.accounts.find_by!(key: "cash")

    post opening_balances_path, params: { opening_balance: { account_id: cash.id, direction: "debit", occurred_on: "", amount: "10" } }

    doc = failed_page
    expect(summary_of(doc)).to eq("Opening balance couldn't be posted. 1 field needs a fix.")
    expect(doc.at_css("label[for='opening_balance_occurred_on']").text).to eq("Cutover date")
    expect(message_under(doc, "opening_balance_occurred_on")).to eq("Cutover date is required")
    expect(doc.css("#flash-messages [role='alert']")).to be_empty
  end

  it "says one thing about each blank tax profile field" do
    post property_tax_profiles_path(property), params: { property_tax_profile: { tax_year: "", schedule_e_property_type: "" } }

    doc = failed_page
    expect(summary_of(doc)).to eq("Tax profile couldn't be saved. 2 fields need a fix.")
    expect(messages_of(doc)).to contain_exactly("Tax year can't be blank", "Schedule E property type can't be blank")
  end

  it "says one thing about each blank receipt correction field" do
    create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant")
    receipt = Receipts::CreateService.call(
      tenancy: tenancy, payer_party: party, amount_cents: 120_000,
      received_on: Date.new(2026, 1, 10), payment_method: "zelle"
    ).value!.data[:receipt]

    post correct_receipt_path(receipt), params: { receipt: { amount: "", received_on: "", payment_method: "zelle" } }

    doc = failed_page
    expect(summary_of(doc)).to eq("Correction couldn't be saved. 2 fields need a fix.")
    expect(messages_of(doc)).to contain_exactly("Amount can't be blank", "Received on can't be blank")
  end
end
