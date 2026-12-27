require "rails_helper"

RSpec.describe "Tenant Portal", type: :request do
  include ActiveSupport::Testing::TimeHelpers
  include ActiveJob::TestHelper
  let(:landlord) { create(:user) }
  let(:entity) { landlord.default_entity }
  let(:property) { create(:property, entity: entity, address: "123 Maple St") }
  let(:unit) { create(:rentable_unit, property: property, name: "Apt 2B") }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1), termination_date: Date.new(2026, 12, 31)) }
  let(:tenant_party) { create(:party, entity: entity, display_name: "Alice Tenant", email_address: "alice@example.com") }
  let(:other_property) { create(:property, entity: entity, address: "999 Other Ave") }
  let(:other_unit) { create(:rentable_unit, property: other_property, name: "Unit 1") }
  let(:other_tenancy) { create(:tenancy, rentable_unit: other_unit, commencement_date: Date.new(2026, 1, 1), termination_date: Date.new(2026, 12, 31)) }
  let(:other_party) { create(:party, entity: entity, display_name: "Bob Other", email_address: "bob@example.com") }

  let!(:rent_term) do
    create(:rent_term, tenancy: tenancy, amount_cents: 150_000, due_day: 1, effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))
  end

  before do
    create(:tenancy_party, tenancy: tenancy, party: tenant_party, role: "tenant", effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))
    create(:tenancy_party, tenancy: other_tenancy, party: other_party, role: "tenant", effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))
    Charges::CreateService.call(tenancy: tenancy, charge_kind: "rent", amount_cents: 150_000, charge_date: Date.new(2026, 11, 1), description: "November Rent")
    @receipt = Receipts::CreateService.call(
      tenancy: tenancy,
      payer_party: tenant_party,
      amount_cents: 100_000,
      received_on: Date.new(2026, 11, 5),
      payment_method: "ach",
      external_reference: "ACH-1001"
    ).value!.data[:receipt]
    @other_receipt = Receipts::CreateService.call(
      tenancy: other_tenancy,
      payer_party: other_party,
      amount_cents: 80_000,
      received_on: Date.new(2026, 11, 6),
      payment_method: "check"
    ).value!.data[:receipt]
    deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 150_000, due_on: Date.new(2026, 1, 1))
    SecurityDepositTransactions::ReceiveService.call(
      security_deposit: deposit,
      party: tenant_party,
      amount_cents: 150_000,
      occurred_on: Date.new(2026, 1, 2),
      memo: "Move-in deposit"
    ).value!
  end

  it "runs the full invite -> accept -> view/download statement & receipt -> revoke lifecycle" do
    # Landlord invites tenant from party page (delivered by email only, never shown to landlord)
    sign_in_as(landlord)
    get party_path(tenant_party)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Tenant portal access")
    expect(response.body).to include('<meta name="turbo-cache-control" content="no-cache">')

    ActionMailer::Base.deliveries.clear
    perform_enqueued_jobs do
      post party_portal_access_path(tenant_party), params: { email: "alice@example.com" }
    end
    expect(response).to redirect_to(party_path(tenant_party))
    expect(flash[:tenant_invite_url]).to be_nil

    mail = ActionMailer::Base.deliveries.last
    expect(mail).to be_present
    expect(mail.to).to eq([ "alice@example.com" ])
    invite_url = mail.text_part.body.to_s[%r{https?://[^\s]+/tenant/invitation\?token=\S+}]
    expect(invite_url).to be_present
    raw_token = Rack::Utils.parse_query(URI.parse(invite_url).query).fetch("token")

    follow_redirect!
    expect(response.body).not_to include("Invitation link")
    expect(response.body).not_to include(raw_token)
    toasts = Nokogiri::HTML(response.body).at_css("#flash-messages").text
    expect(toasts).to include("Tenant portal invitation sent.")
    expect(toasts).not_to include(raw_token)
    expect(response.body).to include("Pending")

    get tenancy_agreement_path(tenancy)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Invite pending")

    # Tenant accepts invitation while signed out (session transitions to tenant user)
    delete session_path
    get tenant_invitation_path(token: raw_token)
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to eq("private, no-store")
    expect(response.body).to include("Create a password")

    patch tenant_invitation_path(token: raw_token), params: { password: "short", password_confirmation: "short" }
    expect(response).to have_http_status(:unprocessable_content)

    overlong = "a" * (ActiveModel::SecurePassword::MAX_PASSWORD_LENGTH_ALLOWED + 1)
    patch tenant_invitation_path(token: raw_token), params: { password: overlong, password_confirmation: overlong }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include("Password is too long")
    expect(TenantPortalAccess.find_by_token(raw_token)).to be_acceptable

    patch tenant_invitation_path(token: raw_token), params: { password: "alice-secure-password", password_confirmation: "alice-secure-password" }
    expect(response).to redirect_to(tenant_root_path)

    # Tenant home redirects straight to sole tenancy
    get root_path
    expect(response).to redirect_to(tenant_root_path)

    get tenant_root_path
    expect(response).to redirect_to(tenant_tenancy_path(tenancy))

    follow_redirect!
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('<meta name="turbo-cache-control" content="no-cache">')
    expect(response.body).to include("123 Maple St")

    property.update!(address: "1st & Main St")
    get tenant_tenancy_path(tenancy)
    expect(Nokogiri::HTML(response.body).at_css("title").text).to eq("#{unit.display_name} · 1st & Main St · Tenant Portal · Yanushi")
    property.update!(address: "123 Maple St")
    get tenant_tenancy_path(tenancy)
    expect(response.body).to include("$500.00")
    expect(response.body).to include("$1,500.00")
    expect(response.body).to include("Move-in deposit")
    expect(response.body).to include("November Rent")
    expect(response.body).not_to include(entity.default_operating_account.name)

    # Statement HTML, PDF, CSV (receivable only)
    get statement_tenant_tenancy_path(tenancy, year: 2026)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("November Rent")
    expect(response.body).not_to include("All financial activity")

    get statement_tenant_tenancy_path(tenancy, year: 2026, format: :pdf)
    expect(response).to have_http_status(:ok)
    expect(response.content_type).to include("application/pdf")

    get statement_tenant_tenancy_path(tenancy, from: "2026-11-01", through: "2026-11-30", format: :pdf)
    expect(response).to have_http_status(:ok)
    expect(response.headers["Content-Disposition"]).to include("2026-11-01-to-2026-11-30.pdf")

    get statement_tenant_tenancy_path(tenancy, through: "2026-11-30", format: :pdf)
    expect(response).to have_http_status(:ok)
    expect(response.headers["Content-Disposition"]).to include("opening-to-2026-11-30.pdf")

    get statement_tenant_tenancy_path(tenancy, year: 2026, format: :csv)
    expect(response).to have_http_status(:ok)
    expect(response.content_type).to include("text/csv")
    expect(response.body).to include("November Rent")

    # Invalid statement date range blocks export (PDF and CSV)
    get statement_tenant_tenancy_path(tenancy, from: "2026-12-31", through: "2026-01-01", format: :pdf)
    expect(response).to redirect_to(statement_tenant_tenancy_path(tenancy, from: "2026-12-31", through: "2026-01-01"))

    get statement_tenant_tenancy_path(tenancy, from: "2026-12-31", through: "2026-01-01", format: :csv)
    expect(response).to redirect_to(statement_tenant_tenancy_path(tenancy, from: "2026-12-31", through: "2026-01-01"))

    # Receipt HTML & PDF
    get tenant_tenancy_receipt_path(tenancy, @receipt)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("ACH-1001")
    expect(response.body).not_to include(entity.default_operating_account.name)

    get tenant_tenancy_receipt_path(tenancy, @receipt, format: :pdf)
    expect(response).to have_http_status(:ok)
    expect(response.content_type).to include("application/pdf")

    # Entity timezone is applied after loading tenancy (Nov 2 02:00 UTC is Nov 1 18:00 America/Los_Angeles;
    # the Nov 5 receipt and Nov 2 fee are both in the future on Nov 1, so only the Nov 1 $1,500 rent charge is due)
    entity.update!(timezone: "America/Los_Angeles")
    Charges::CreateService.call(tenancy: tenancy, charge_kind: "other", amount_cents: 25_000, charge_date: Date.new(2026, 11, 2), description: "Tomorrow Fee")
    travel_to(Time.utc(2026, 11, 2, 2, 0, 0)) do
      get tenant_tenancy_path(tenancy)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("$1,500.00 due")
      expect(response.body).not_to include("$1,750.00")
      expect(response.body).to include("Amount due as of Nov 1, 2026")

      get tenant_tenancy_receipt_path(tenancy, @receipt)
      expect(response).to have_http_status(:ok)
    end

    # Isolation: cannot view another tenant's tenancy/receipt or landlord routes
    get tenant_tenancy_path(other_tenancy)
    expect(response).to have_http_status(:not_found)

    get tenant_tenancy_receipt_path(tenancy, @other_receipt)
    expect(response).to have_http_status(:not_found)

    get dashboard_path(entity_id: entity.id)
    expect(response).to have_http_status(:not_found)

    get entities_path
    expect(response).to redirect_to(tenant_root_path)

    # Re-visiting used invite link returns 410 Gone
    get tenant_invitation_path(token: raw_token)
    expect(response).to have_http_status(:gone)

    patch tenant_invitation_path(token: raw_token), params: { password: "new-password", password_confirmation: "new-password" }
    expect(response).to have_http_status(:gone)

    # Signing in fresh as a tenant-only user redirects to tenant_root_url
    delete session_path
    post session_path, params: { email: "alice@example.com", password: "alice-secure-password" }
    expect(response).to redirect_to(tenant_root_url)

    # Landlord revokes access and sees active status on agreement beforehand
    delete session_path
    sign_in_as(landlord)
    get tenancy_agreement_path(tenancy)
    expect(response.body).to include("Portal active")

    # Invite/revoke error feedback paths
    post party_portal_access_path(tenant_party), params: { email: "alice@example.com" }
    expect(response).to redirect_to(party_path(tenant_party))
    expect(flash[:alert]).to include("already has active portal access")

    delete party_portal_access_path(tenant_party)
    expect(response).to redirect_to(party_path(tenant_party))
    expect(tenant_party.reload.current_tenant_portal_access).to be_nil

    delete party_portal_access_path(tenant_party)
    expect(response).to redirect_to(party_path(tenant_party))
    expect(flash[:alert]).to include("No active or pending")
  end

  it "keeps the invitation token out of the request log" do
    raw_token = TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]
    log = StringIO.new
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log)

    get tenant_invitation_path(token: raw_token)

    expect(response).to have_http_status(:ok)
    expect(log.string).to include('Started GET "/tenant/invitation?token=[FILTERED]"')
    expect(log.string).not_to include(raw_token)
  ensure
    Rails.logger = original_logger
  end

  it "handles multi-tenancy index, dual-role users, invalid invites, and zero-access fallback" do
    # Dual-role user with both landlord membership and tenant portal access
    invite_token = TenantPortal::InviteService.call(
      party: tenant_party, entity: entity, invited_by: landlord, email: landlord.email
    ).value!.data[:raw_token]

    sign_in_as(landlord)
    get dashboard_path(entity_id: entity.id)
    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.at_css("#navigation-drawer").text).not_to include("Tenant portal")

    get tenant_root_path
    expect(response).to redirect_to(root_path)

    get tenant_invitation_path(token: invite_token)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Accept invitation")

    patch tenant_invitation_path(token: invite_token)
    expect(response).to redirect_to(tenant_root_path)

    get dashboard_path(entity_id: entity.id)
    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.at_css("aside a[href='#{tenant_root_path}']")).to be_present
    expect(doc.at_css("#navigation-drawer a[href='#{tenant_root_path}']")).to be_present

    # Link second tenancy to same user -> index lists both
    second_party = create(:party, entity: entity, display_name: "Landlord As Tenant", email_address: landlord.email)
    create(:tenancy_party, tenancy: other_tenancy, party: second_party, role: "tenant", effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))
    second_token = TenantPortal::InviteService.call(
      party: second_party, entity: entity, invited_by: landlord, email: landlord.email
    ).value!.data[:raw_token]
    TenantPortal::AcceptInvitationService.call(token: second_token, current_user: landlord)

    get tenant_tenancies_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("123 Maple St")
    expect(response.body).to include("999 Other Ave")

    # Viewing a tenancy with no security deposit succeeds
    get tenant_tenancy_path(other_tenancy)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("No deposit requirement recorded")

    # Zero-access user renders empty state at / and cannot reach /entities
    delete session_path
    orphan = create(:user, email: "orphan@example.com", password: "password", skip_default_entity_provisioning: true)
    sign_in_as(orphan)
    get root_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("No active access")

    get entities_path
    expect(response).to redirect_to(root_path)

    get tenant_invitation_path(token: "does-not-exist")
    expect(response).to have_http_status(:gone)
  end

  it "computes index balances using each tenancy entity's local date" do
    la_entity = create(:entity, name: "LA Entity", timezone: "America/Los_Angeles")
    la_property = create(:property, entity: la_entity, address: "400 Sunset Blvd")
    la_unit = create(:rentable_unit, property: la_property, name: "Unit LA")
    la_tenancy = create(:tenancy, rentable_unit: la_unit, commencement_date: Date.new(2026, 1, 1), termination_date: Date.new(2026, 12, 31))
    la_party = create(:party, entity: la_entity, display_name: "Multi Tenant", email_address: "multi@example.com")
    create(:tenancy_party, tenancy: la_tenancy, party: la_party, role: "tenant", effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))

    utc_entity = create(:entity, name: "UTC Entity", timezone: "UTC")
    utc_property = create(:property, entity: utc_entity, address: "500 Greenwich Rd")
    utc_unit = create(:rentable_unit, property: utc_property, name: "Unit UTC")
    utc_tenancy = create(:tenancy, rentable_unit: utc_unit, commencement_date: Date.new(2026, 1, 1), termination_date: Date.new(2026, 12, 31))
    utc_party = create(:party, entity: utc_entity, display_name: "Multi Tenant", email_address: "multi@example.com")
    create(:tenancy_party, tenancy: utc_tenancy, party: utc_party, role: "tenant", effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))

    Charges::CreateService.call(tenancy: la_tenancy, charge_kind: "other", amount_cents: 12_300, charge_date: Date.new(2026, 11, 2), description: "LA Nov 2 Charge")
    Charges::CreateService.call(tenancy: utc_tenancy, charge_kind: "other", amount_cents: 45_600, charge_date: Date.new(2026, 11, 2), description: "UTC Nov 2 Charge")

    multi_user = create(:user, email: "multi@example.com", password: "password", skip_default_entity_provisioning: true)
    create(:tenant_portal_access, :accepted, entity: la_entity, party: la_party, user: multi_user, invited_email: multi_user.email)
    create(:tenant_portal_access, :accepted, entity: utc_entity, party: utc_party, user: multi_user, invited_email: multi_user.email)

    sign_in_as(multi_user)

    travel_to(Time.utc(2026, 11, 2, 2, 0, 0)) do
      get tenant_tenancies_path
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)

      la_row = doc.css("tbody tr").find { |tr| tr.text.include?("400 Sunset Blvd") }
      utc_row = doc.css("tbody tr").find { |tr| tr.text.include?("500 Greenwich Rd") }
      expect(la_row.text).to include("Settled")
      expect(la_row.text).not_to include("$123.00")
      expect(utc_row.text).to include("$456.00")

      get tenant_tenancy_path(la_tenancy)
      expect(response.body).to include("Settled")
      expect(response.body).not_to include("$123.00")

      get tenant_tenancy_path(utc_tenancy)
      expect(response.body).to include("$456.00")
    end
  end


  describe "accepting an invitation while someone else is signed in" do
    let(:raw_token) { TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token] }

    before { sign_in_as(landlord) }

    it "switches the browser to the tenant's account" do
      patch tenant_invitation_path(token: raw_token), params: { password: "tenant-password", password_confirmation: "tenant-password" }

      expect(response).to redirect_to(tenant_root_path)
      expect(Session.where(user: landlord)).to be_empty
      expect(User.find_by!(email: "alice@example.com").sessions.count).to eq(1)
    end

    it "keeps them signed in and shows the form again when the password is wrong" do
      create(:user, email: "alice@example.com", password: "existing-password")

      patch tenant_invitation_path(token: raw_token), params: { password: "wrong-password" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Enter your existing password to link this tenancy.")
      expect(landlord.sessions.count).to eq(1)
    end

    it "says the link is no longer valid when it is revoked before it can be accepted" do
      raw_token
      allow(TenantPortal::AcceptInvitationService).to receive(:call)
        .and_return(ServiceResult.failure(error: "This invitation link is invalid or has expired.", code: :invalid_or_expired))

      patch tenant_invitation_path(token: raw_token), params: { password: "tenant-password", password_confirmation: "tenant-password" }

      expect(response).to have_http_status(:gone)
    end
  end
end
