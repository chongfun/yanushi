require "rails_helper"

RSpec.describe TenantPortalMailer, type: :mailer do
  it "sends an invitation email with the acceptance link and expiry date" do
    entity = create(:entity, name: "Oak Street Rentals")
    party = create(:party, entity: entity, display_name: "Alice Tenant", email_address: "alice@example.com")
    raw_token = "raw-invite-token-123"
    access = create(:tenant_portal_access, entity: entity, party: party, invited_email: "alice@example.com")

    mail = described_class.invitation(access, raw_token)

    expect(mail.to).to eq([ "alice@example.com" ])
    expect(mail.subject).to include("Oak Street Rentals")
    expect(mail.body.encoded).to include("/tenant/invitation?token=#{raw_token}")
    expect(mail.html_part.body.to_s).to include("Alice Tenant")
    expect(mail.text_part.body.to_s).to include("Alice Tenant")
  end

  it "names the landlord the way tenants know them" do
    entity = create(:entity, name: "Personal", tenant_facing_name: "Oak Street Rentals")
    party = create(:party, entity: entity, email_address: "alice@example.com")
    access = create(:tenant_portal_access, entity: entity, party: party, invited_email: "alice@example.com")

    mail = described_class.invitation(access, "raw-invite-token-123")

    expect(mail.subject).to eq("You're invited to the Oak Street Rentals tenant portal")
    expect(mail.html_part.body.to_s).to include("Oak Street Rentals")
    expect(mail.text_part.body.to_s).to include("Oak Street Rentals")
    expect(mail.body.encoded).not_to include("Personal")
  end
end
