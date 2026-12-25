require "rails_helper"

# What a tenant reads and hears in the portal: where errors show, how links
# are named, and how a lease that has ended is worded.
RSpec.describe "Tenant portal wording and errors", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:landlord) { create(:user) }
  let(:entity) { landlord.default_entity }
  let(:property) { create(:property, entity: entity, address: "123 Maple St") }
  let(:unit) { create(:rentable_unit, property: property, name: "Apt 2B") }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1), termination_date: Date.new(2026, 12, 31)) }
  let(:tenant_party) { create(:party, entity: entity, display_name: "Alice Tenant", email_address: "alice@example.com") }

  let(:now) { Time.utc(2026, 11, 15, 12) }

  around { |example| travel_to(now) { example.run } }

  before do
    create(:tenancy_party, tenancy: tenancy, party: tenant_party, role: "tenant",
           effective_from: tenancy.commencement_date, effective_until: tenancy.termination_date)
    create(:rent_term, tenancy: tenancy, amount_cents: 150_000, due_day: 1,
           effective_from: tenancy.commencement_date, effective_until: tenancy.termination_date)
  end

  def sign_in_as_tenant(party = tenant_party)
    access = create(:tenant_portal_access, :accepted, entity: entity, party: party)
    sign_in_as(access.user)
  end

  def pay(amount_cents, date, on: tenancy, party: tenant_party)
    Receipts::CreateService.call(
      tenancy: on, payer_party: party, amount_cents: amount_cents, received_on: date, payment_method: "ach"
    ).value!.data[:receipt]
  end

  def page_doc
    Nokogiri::HTML(response.body)
  end

  def toasts
    page_doc.css("#flash-messages [role='alert']")
  end

  describe "the invitation" do
    let(:raw_token) { TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token] }

    it "names the property in its heading and the landlord's entity above it" do
      get tenant_invitation_path(token: raw_token)

      doc = page_doc
      expect(doc.at_css("h1").text).to eq("123 Maple St")
      expect(doc.at_css("main p").text).to eq("Tenant portal invitation · #{entity.name}")
      expect(doc.at_css("#invite-password")["autofocus"]).to be_present
    end

    it "names the landlord the way tenants know them" do
      entity.update!(tenant_facing_name: "Evergreen Rentals")

      get tenant_invitation_path(token: raw_token)

      expect(page_doc.at_css("main p").text).to eq("Tenant portal invitation · Evergreen Rentals")
    end

    it "names every property when the invited person rents more than one" do
      second = create(:tenancy, rentable_unit: create(:rentable_unit, property: create(:property, entity: entity, address: "9 Oak Rd")))
      create(:tenancy_party, tenancy: second, party: tenant_party, role: "tenant")

      get tenant_invitation_path(token: raw_token)

      expect(page_doc.at_css("h1").text).to eq("123 Maple St and 9 Oak Rd")
    end

    it "shows passwords that do not match inside the form, on the second field" do
      patch tenant_invitation_path(token: raw_token), params: { password: "long-password", password_confirmation: "different" }

      expect(response).to have_http_status(:unprocessable_content)
      doc = page_doc
      expect(toasts).to be_empty
      summary = doc.at_css("form [role='alert']")
      expect(summary.text).to eq("Passwords did not match.")
      expect(summary["data-controller"]).to eq("form-errors")

      field = doc.at_css("#invite-password-confirmation")
      expect(field["aria-invalid"]).to eq("true")
      expect(doc.at_css("##{field['aria-describedby']}").text).to eq("Passwords did not match.")
      expect(doc.at_css("#invite-password")["aria-invalid"]).to be_nil
      expect(doc.at_css("#invite-password")["autofocus"]).to be_nil
    end

    it "puts a password that is too short on the first field" do
      patch tenant_invitation_path(token: raw_token), params: { password: "short", password_confirmation: "short" }

      doc = page_doc
      expect(toasts).to be_empty
      expect(doc.at_css("#invite-password")["aria-invalid"]).to eq("true")
      expect(doc.at_css("#invite-password-error").text).to eq("Password must be at least 8 characters.")
      expect(doc.at_css("#invite-password-confirmation")["aria-invalid"]).to be_nil
    end

    it "says a wrong existing password is wrong, in place of asking for it again" do
      create(:user, email: "alice@example.com", password: "existing-password")

      patch tenant_invitation_path(token: raw_token), params: { password: "wrong-password" }

      expect(response).to have_http_status(:unprocessable_content)
      doc = page_doc
      expect(toasts).to be_empty
      expect(doc.at_css("form [role='alert']").text).to eq("That password is not correct. Try again.")
      expect(doc.at_css("#invite-password")["aria-invalid"]).to eq("true")
      expect(doc.css("form p").map(&:text).join).to include("Enter your existing password to link this tenancy.")
    end

    it "asks for the existing password when none was sent" do
      create(:user, email: "alice@example.com", password: "existing-password")

      patch tenant_invitation_path(token: raw_token), params: { password: "" }

      expect(page_doc.at_css("form [role='alert']").text).to include("Enter your existing password to link this tenancy.")
    end

    it "shows a link that stopped working once, on the page and not as a toast" do
      allow(TenantPortal::AcceptInvitationService).to receive(:call)
        .and_return(ServiceResult.failure(error: "This invitation link is invalid or has expired.", code: :invalid_or_expired))

      patch tenant_invitation_path(token: raw_token), params: { password: "tenant-password", password_confirmation: "tenant-password" }

      expect(response).to have_http_status(:gone)
      expect(toasts).to be_empty
      expect(page_doc.at_css("h1").text).to eq("Invitation unavailable")
    end

    it "shows a failure that is about no field without marking one" do
      allow(TenantPortal::AcceptInvitationService).to receive(:call)
        .and_return(ServiceResult.failure(error: "Could not accept invitation.", code: :accept_failed))

      patch tenant_invitation_path(token: raw_token), params: { password: "tenant-password", password_confirmation: "tenant-password" }

      doc = page_doc
      expect(doc.at_css("form [role='alert']").text).to eq("Could not accept invitation.")
      expect(doc.css("[aria-invalid='true']")).to be_empty
    end
  end

  describe "the tenancy page" do
    before do
      Charges::CreateService.call(tenancy: tenancy, charge_kind: "rent", amount_cents: 150_000, charge_date: Date.new(2026, 10, 1), description: "October Rent").value!
      Charges::CreateService.call(tenancy: tenancy, charge_kind: "rent", amount_cents: 150_000, charge_date: Date.new(2026, 11, 1), description: "November Rent").value!
      pay(150_000, Date.new(2026, 10, 3))
      pay(100_000, Date.new(2026, 11, 5))
      sign_in_as_tenant
    end

    it "names the landlord the way tenants know them above the address" do
      entity.update!(tenant_facing_name: "Evergreen Rentals")

      get tenant_tenancy_path(tenancy)

      expect(page_doc.at_css(".yn-eyebrow").text.strip).to eq("Evergreen Rentals")
    end

    it "tells the tenant how to reach the landlord, with links to call and to write" do
      entity.update!(tenant_facing_name: "Evergreen Rentals", phone_number: "(541) 555-0142",
                     email_address: "office@example.com", mailing_address: "84 Maple Avenue")

      get tenant_tenancy_path(tenancy)

      section = page_doc.at_css("section[aria-labelledby='tenant-landlord-heading']")
      expect(section.at_css("h2").text).to eq("Contact your landlord")
      expect(section.css("dt").map(&:text)).to eq([ "Landlord", "Phone", "Email", "Mailing address" ])
      expect(section.css("dd").map { |dd| dd.text.strip }).to eq([ "Evergreen Rentals", "(541) 555-0142", "office@example.com", "84 Maple Avenue" ])
      expect(section.css("a").map { |link| link["href"] }).to eq([ "tel:5415550142", "mailto:office@example.com" ])
    end

    it "shows only the contact details the landlord filled in" do
      entity.update!(email_address: "office@example.com")

      get tenant_tenancy_path(tenancy)

      expect(page_doc.css("section[aria-labelledby='tenant-landlord-heading'] dt").map(&:text)).to eq([ "Landlord", "Email" ])
    end

    it "leaves the contact section out when the landlord gave no details" do
      get tenant_tenancy_path(tenancy)

      expect(page_doc.at_css("#tenant-landlord-heading")).to be_nil
    end

    it "says a voided payment is voided" do
      Receipts::VoidService.call(receipt: pay(5_000, Date.new(2026, 11, 8)), reason: "Entered twice")

      get statement_tenant_tenancy_path(tenancy, year: 2026)

      text = page_doc.at_css("main").text
      expect(text).to include("Voided")
      expect(text).not_to include("Corrected")
    end

    it "gives every receipt link its own name" do
      get tenant_tenancy_path(tenancy)

      doc = page_doc
      names = doc.css("main a").map { |link| link["aria-label"] || link.text.strip }
      expect(names).to include(
        "View receipt, Nov 5, 2026, $1,000.00", "PDF of receipt, Nov 5, 2026, $1,000.00",
        "View receipt, Oct 3, 2026, $1,500.00", "PDF of receipt, Oct 3, 2026, $1,500.00",
        "Payment received · ACH, Nov 5, 2026", "Payment received · ACH, Oct 3, 2026"
      )
      expect(names.tally.select { |_name, count| count > 1 }).to be_empty

      # The spoken name starts with the words on screen, for voice control.
      doc.css("main a[aria-label]").each { |link| expect(link["aria-label"]).to start_with(link.text.strip) }
      expect(doc.css("main a").select { |link| link.text.strip == "PDF" }.map { |link| link["class"] }).to all(include("yn-tap"))
    end

    it "writes the payment method the way the landlord's pages do" do
      get tenant_tenancy_path(tenancy)

      expect(response.body).to include("Payment received · ACH")
      expect(response.body).not_to include("Payment received - Ach")
    end

    it "calls the balance and rent current while the lease runs" do
      get tenant_tenancy_path(tenancy)

      expect(response.body).to include("Current balance", "Current rent")
      expect(page_doc.css("main [role='status']")).to be_empty
    end

    context "after the lease has ended" do
      let(:now) { Time.utc(2028, 2, 10, 12) }

      it "says so and stops calling the balance and rent current" do
        get tenant_tenancy_path(tenancy)

        doc = page_doc
        expect(doc.at_css("main [role='status']").text.strip).to eq("This lease ended on Dec 31, 2026.")
        expect(response.body).not_to include("Current balance", "Current rent")
        expect(doc.css("main .uppercase").map(&:text)).to include("Balance", "Rent")
      end

      it "opens the statement on the last year with activity and offers only the lease's years" do
        get statement_tenant_tenancy_path(tenancy)

        doc = page_doc
        expect(doc.at_css("main [role='status']").text.strip).to eq("This lease ended on Dec 31, 2026.")
        expect(doc.css("#stmt-year option").map(&:text)).to eq([ "Custom range", "2026" ])
        expect(doc.at_css("#stmt-year option[selected]").text).to eq("2026")
        expect(doc.css("main tbody tr").size).to eq(4)
      end

      it "keeps a year the tenant asked for in the list" do
        get statement_tenant_tenancy_path(tenancy, year: 2028)

        expect(page_doc.css("#stmt-year option").map(&:text)).to eq([ "Custom range", "2026", "2028" ])
      end

      it "counts a payment made after the lease ended" do
        pay(50_000, Date.new(2027, 1, 20))

        get statement_tenant_tenancy_path(tenancy)

        expect(page_doc.at_css("#stmt-year option[selected]").text).to eq("2027")
      end

      it "counts a charge forgiven in a later year, and shows the forgiveness" do
        november_rent = tenancy.charges.find_by!(description: "November Rent")
        ChargeWaivers::CreateService.call(charge: november_rent, amount_cents: 50_000, occurred_on: Date.new(2027, 3, 4), memo: "Goodwill").value!

        get statement_tenant_tenancy_path(tenancy)

        doc = page_doc
        expect(doc.css("#stmt-year option").map(&:text)).to eq([ "Custom range", "2026", "2027" ])
        expect(doc.at_css("#stmt-year option[selected]").text).to eq("2027")
        expect(doc.css("main tbody tr").map { |row| row.at_css("td").text }).to eq([ "Mar 4, 2027" ])
      end

      it "counts a charge voided in a later year" do
        november_rent = tenancy.charges.find_by!(description: "November Rent")
        Charges::VoidService.call(charge: november_rent, occurred_on: Date.new(2027, 2, 1), reason: "Charged in error").value!

        get statement_tenant_tenancy_path(tenancy)

        expect(page_doc.at_css("#stmt-year option[selected]").text).to eq("2027")
      end
    end

    it "leaves out a year when the property had activity and the lease had none" do
      earlier = create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2024, 1, 1), termination_date: Date.new(2024, 12, 31))
      earlier_party = create(:party, entity: entity)
      create(:tenancy_party, tenancy: earlier, party: earlier_party, role: "tenant")
      pay(90_000, Date.new(2024, 6, 1), on: earlier, party: earlier_party)

      get statement_tenant_tenancy_path(tenancy)

      expect(page_doc.css("#stmt-year option").map(&:text)).to eq([ "Custom range", "2026" ])
    end

    it "offers the year of a charge made before the lease began" do
      Charges::CreateService.call(tenancy: tenancy, charge_kind: "other", amount_cents: 5_000, charge_date: Date.new(2025, 12, 20), description: "Application fee").value!

      get statement_tenant_tenancy_path(tenancy)

      expect(page_doc.css("#stmt-year option").map(&:text)).to eq([ "Custom range", "2025", "2026" ])
    end

    it "does not offer a year for a deposit alone, since a statement has no row for one" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 150_000, due_on: Date.new(2026, 1, 1))
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit, party: tenant_party, amount_cents: 150_000, occurred_on: Date.new(2025, 12, 20)
      ).value!

      get statement_tenant_tenancy_path(tenancy)

      expect(page_doc.css("#stmt-year option").map(&:text)).to eq([ "Custom range", "2026" ])
    end

    it "shows a bad date range once, and ties the disabled downloads to it" do
      get statement_tenant_tenancy_path(tenancy, from: "2026-06-30", through: "2026-03-01")

      doc = page_doc
      expect(toasts).to be_empty
      alerts = doc.css("main [role='alert']")
      expect(alerts.size).to eq(1)
      expect(alerts.first.text.strip).to eq("From date cannot be after through date. Change the dates above to see a statement.")
      expect(doc.css("main button[disabled]").map { |button| button["aria-describedby"] }).to eq([ alerts.first["id"] ] * 2)
    end
  end

  it "names each tenancy in the list by its address and unit" do
    second_unit = create(:rentable_unit, property: property, name: "Apt 3C")
    second = create(:tenancy, rentable_unit: second_unit, commencement_date: Date.new(2026, 1, 1))
    create(:tenancy_party, tenancy: second, party: tenant_party, role: "tenant")
    sign_in_as_tenant

    get tenant_tenancies_path

    links = page_doc.css("main a.yn-row-link")
    expect(links.map(&:text)).to eq([ "123 Maple St", "123 Maple St" ])
    expect(links.map { |link| link["aria-label"] }).to contain_exactly("123 Maple St, #{unit.display_name}", "123 Maple St, #{second_unit.display_name}")
  end

  it "makes the header links tall enough to tap" do
    create(:tenant_portal_access, :accepted, entity: entity, party: tenant_party, user: landlord, invited_email: landlord.email)
    sign_in_as(landlord)

    get tenant_tenancy_path(tenancy)

    header = page_doc.at_css("header")
    expect(header.at_css("a[href='#{tenant_root_path}']")["class"]).to include("py-0.5")
    expect(header.css("a").find { |link| link.text == "Landlord view" }["class"]).to include("yn-tap")
  end
end
