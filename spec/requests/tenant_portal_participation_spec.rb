require "rails_helper"

RSpec.describe "Tenant portal participation dates", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:entity) { create(:entity, timezone: "UTC") }
  let(:property) { create(:property, entity: entity, address: "123 Maple St") }
  let(:tenancy) do
    create(:tenancy, rentable_unit: create(:rentable_unit, property: property), agreement_type: "month_to_month",
                     commencement_date: Date.new(2026, 1, 1), termination_date: nil)
  end
  let(:leaver) { create(:party, entity: entity, display_name: "Alice Leaver") }
  let(:joiner) { create(:party, entity: entity, display_name: "Carol Joiner") }

  around { |example| travel_to(Time.utc(2026, 11, 15, 12)) { example.run } }

  before do
    create(:tenancy_party, tenancy: tenancy, party: leaver, effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 6, 30))
    create(:tenancy_party, tenancy: tenancy, party: joiner, effective_from: Date.new(2026, 7, 1), effective_until: nil)
    charge("Spring charge", 40_000, Date.new(2026, 3, 1))
    charge("Autumn charge", 90_000, Date.new(2026, 10, 1))
    @spring_receipt = pay(leaver, 10_000, Date.new(2026, 3, 5), "SPRING-REF")
    @autumn_receipt = pay(joiner, 20_000, Date.new(2026, 10, 5), "AUTUMN-REF")
    deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 70_000, due_on: Date.new(2026, 1, 1))
    { leaver => [ "Spring deposit", Date.new(2026, 1, 2) ], joiner => [ "Autumn deposit", Date.new(2026, 7, 2) ] }.each do |party, (memo, date)|
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit, party: party, amount_cents: 35_000, occurred_on: date, memo: memo
      ).value!
    end
  end

  def charge(description, amount_cents, date)
    Charges::CreateService.call(tenancy: tenancy, charge_kind: "other", amount_cents: amount_cents, charge_date: date, description: description).value!
  end

  def pay(party, amount_cents, date, reference)
    Receipts::CreateService.call(
      tenancy: tenancy, payer_party: party, amount_cents: amount_cents, received_on: date,
      payment_method: "check", external_reference: reference
    ).value!.data[:receipt]
  end

  def sign_in_as_tenant(party)
    access = create(:tenant_portal_access, :accepted, entity: entity, party: party)
    sign_in_as(access.user)
    access.user
  end

  it "stops at the last day for a tenant who left a continuing tenancy" do
    sign_in_as_tenant(leaver)

    get tenant_tenancy_path(tenancy)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("You were a tenant here through Jun 30, 2026")
    expect(response.body).to include("$300.00 due", "Amount due as of Jun 30, 2026", "Spring charge", "Spring deposit")
    expect(response.body).not_to include("Autumn")
    expect(response.body).not_to include("Carol Joiner")
    expect(response.body).not_to include("$1,000.00")

    # The default statement and an explicit wider range both stop at June 30.
    [ {}, { year: 2026 }, { from: "2026-01-01", through: "2026-11-15" } ].each do |params|
      get statement_tenant_tenancy_path(tenancy, params)
      expect(response.body).to include("Spring charge", "Balance on Jun 30, 2026")
      expect(response.body).not_to include("Autumn charge")
    end

    get statement_tenant_tenancy_path(tenancy, year: 2026, format: :csv)
    expect(response.body).to include("Spring charge", "Alice Leaver")
    expect(response.body).not_to include("Autumn charge")
    expect(response.body).not_to include("Carol Joiner")

    allow(Tenancies::StatementPdfService).to receive(:call).and_call_original
    get statement_tenant_tenancy_path(tenancy, year: 2026, format: :pdf)
    expect(response.content_type).to include("application/pdf")
    expect(Tenancies::StatementPdfService).to have_received(:call).with(hash_including(names_as_of: Date.new(2026, 6, 30)))

    get tenant_tenancy_receipt_path(tenancy, @spring_receipt)
    expect(response).to have_http_status(:ok)
    [ :html, :pdf ].each do |format|
      get tenant_tenancy_receipt_path(tenancy, @autumn_receipt, format: format)
      expect(response).to have_http_status(:not_found)
    end
  end

  it "refuses a statement and its exports for a period outside the tenant's dates" do
    sign_in_as_tenant(leaver)
    params = { from: "2026-08-01", through: "2026-11-15" }

    get statement_tenant_tenancy_path(tenancy, params)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Statements only cover the dates you were a tenant")
    expect(response.body).not_to include("Autumn charge")

    [ :pdf, :csv ].each do |format|
      get statement_tenant_tenancy_path(tenancy, params.merge(format: format))
      expect(response).to redirect_to(statement_tenant_tenancy_path(tenancy, params))
    end
  end

  it "starts at the first day for a tenant who joined later, carrying the balance forward" do
    sign_in_as_tenant(joiner)

    get tenant_tenancy_path(tenancy)
    expect(response.body).to include("$1,000.00 due", "Autumn charge", "Autumn deposit")
    expect(response.body).not_to include("Spring")
    expect(response.body).not_to include("Alice Leaver")
    expect(response.body).not_to include("You were a tenant here through")

    get statement_tenant_tenancy_path(tenancy, year: 2026)
    expect(statement_summary).to include("Previous balance, before Jul 1, 2026" => "$300.00 due")
    expect(response.body).to include("Autumn charge")
    expect(response.body).not_to include("Spring charge")

    get tenant_tenancy_receipt_path(tenancy, @spring_receipt)
    expect(response).to have_http_status(:not_found)
  end

  it "hides the gap in a statement that spans two stays" do
    create(:tenancy_party, tenancy: tenancy, party: leaver, effective_from: Date.new(2026, 11, 1), effective_until: nil)
    charge("Return charge", 5_000, Date.new(2026, 11, 2))
    sign_in_as_tenant(leaver)

    get statement_tenant_tenancy_path(tenancy, year: 2026)
    expect(response.body).to include("Spring charge", "Return charge", "$1,050.00 due")
    expect(response.body).not_to include("Autumn charge")
  end

  it "accounts for the gap between two stays in the page summary without listing it" do
    create(:tenancy_party, tenancy: tenancy, party: leaver, effective_from: Date.new(2026, 11, 1), effective_until: nil)
    charge("Return charge", 5_000, Date.new(2026, 11, 2))
    sign_in_as_tenant(leaver)

    get statement_tenant_tenancy_path(tenancy, year: 2026)

    expect(statement_summary).to eq(
      "Previous balance, before Jan 1, 2026" => "Settled",
      "Charges" => "$450.00",
      "Payments and credits" => "\u2212$100.00",
      "Activity on dates not shown here" => "$700.00",
      "Balance on Dec 31, 2026" => "$1,050.00 due"
    )
    expect(response.body).not_to include("Autumn")
  end

  it "accounts for the gap between two stays in the export totals without listing it" do
    create(:tenancy_party, tenancy: tenancy, party: leaver, effective_from: Date.new(2026, 11, 1), effective_until: nil)
    charge("Return charge", 5_000, Date.new(2026, 11, 2))
    sign_in_as_tenant(leaver)

    get statement_tenant_tenancy_path(tenancy, year: 2026, format: :csv)
    totals = CSV.parse(response.body).select { |row| row.size == 2 }.to_h

    expect(totals).to include(
      "Previous balance" => "$0.00", "Charges" => "$450.00", "Payments and credits" => "-$100.00",
      "Activity on dates not shown here" => "$700.00", "Balance" => "$1,050.00"
    )
    expect(response.body).not_to include("Autumn")

    get statement_tenant_tenancy_path(tenancy, year: 2026, format: :pdf)
    runs = pdf_text_runs(response.body)

    expect(runs.each_cons(2)).to include([ "Activity on dates not shown here", "$700.00" ], [ "Balance on Dec 31, 2026", "$1,050.00 due" ])
    expect(runs.join(" ")).not_to include("Autumn")
  end

  it "shows recent activity from an earlier stay when the gap was busy" do
    create(:tenancy_party, tenancy: tenancy, party: leaver, effective_from: Date.new(2026, 11, 1), effective_until: nil)
    5.times { |i| charge("Gap charge #{i}", 1_000, Date.new(2026, 8, 1 + i)) }
    sign_in_as_tenant(leaver)

    get tenant_tenancy_path(tenancy)
    expect(response.body).to include("Spring charge")
    expect(response.body).not_to include("No account activity recorded yet")
    expect(response.body).not_to include("Gap charge")
  end

  it "leaves out a tenancy the tenant has not joined yet" do
    future = create(:party, entity: entity)
    create(:tenancy_party, tenancy: tenancy, party: future, effective_from: Date.new(2026, 12, 1), effective_until: nil)
    sign_in_as_tenant(future)

    get tenant_tenancies_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("No tenancies are currently linked")

    get tenant_tenancy_path(tenancy)
    expect(response).to have_http_status(:not_found)
  end

  it "lists the balance as of the day the tenant left" do
    user = sign_in_as_tenant(leaver)
    second = create(:tenancy, rentable_unit: create(:rentable_unit, property: create(:property, entity: entity, address: "9 New Home Rd")),
                              agreement_type: "month_to_month", commencement_date: Date.new(2026, 7, 1), termination_date: nil)
    second_party = create(:party, entity: entity)
    create(:tenancy_party, tenancy: second, party: second_party)
    create(:tenant_portal_access, :accepted, entity: entity, party: second_party, user: user, invited_email: user.email)

    get tenant_tenancies_path
    rows = Nokogiri::HTML(response.body).css("tbody tr").map { |row| row.text.squish }
    expect(rows.find { |row| row.include?("123 Maple St") }).to include("$300.00 due", "As of Jun 30, 2026")
    expect(rows.find { |row| row.include?("9 New Home Rd") }).not_to include("As of")
  end
end
