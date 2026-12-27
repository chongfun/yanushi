require "rails_helper"

RSpec.describe "TenantPortal Services", type: :service do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers
  let(:landlord) { create(:user) }
  let(:entity) { landlord.default_entity }
  let(:other_entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1), termination_date: Date.new(2026, 12, 31)) }
  let(:tenant_party) { create(:party, entity: entity, display_name: "Alice Tenant", email_address: "alice@example.com") }
  let(:guarantor_party) { create(:party, entity: entity, display_name: "Gary Guarantor", email_address: "gary@example.com") }

  before do
    create(:tenancy_party, tenancy: tenancy, party: tenant_party, role: "tenant", effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))
    create(:tenancy_party, tenancy: tenancy, party: guarantor_party, role: "guarantor", effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))
  end

  # Accepting an invitation locks only the access row, so it can commit between
  # the moment a landlord action reads that row and the moment it writes to it.
  def accept_after_loading_current_access(raw_token)
    allow(tenant_party).to receive(:current_tenant_portal_access).and_wrap_original do |original|
      original.call.tap do
        TenantPortal::AcceptInvitationService.call(
          token: raw_token, password: "tenant-password", password_confirmation: "tenant-password"
        ).value!
      end
    end
  end

  describe TenantPortal::InviteService do
    it "validates ownership, tenant role, email, and replaces pending invites while blocking active ones" do
      expect(described_class.call(party: tenant_party, entity: other_entity, invited_by: landlord).failure.code).to eq(:not_found)
      expect(described_class.call(party: guarantor_party, entity: entity, invited_by: landlord).failure.code).to eq(:not_a_tenant)
      expect(described_class.call(party: tenant_party, entity: entity, invited_by: landlord, email: "bad-email").failure.code).to eq(:invalid_email)

      first = described_class.call(party: tenant_party, entity: entity, invited_by: landlord)
      expect(first).to be_success
      first_access = first.value!.data[:tenant_portal_access]
      first_token = first.value!.data[:raw_token]
      expect(first_access.token_digest).to eq(TenantPortalAccess.digest_token(first_token))
      expect(first_access.token_digest).not_to eq(first_token)

      # Re-inviting while pending revokes the previous invite
      second = described_class.call(party: tenant_party, entity: entity, invited_by: landlord, email: "alice2@example.com")
      expect(second).to be_success
      expect(first_access.reload).to be_revoked
      expect(first_access.token_digest).to be_nil
      expect(second.value!.data[:tenant_portal_access].invited_email).to eq("alice2@example.com")

      # Once accepted, inviting again fails with :already_active
      accept_res = TenantPortal::AcceptInvitationService.call(
        token: second.value!.data[:raw_token],
        password: "secure-password-1",
        password_confirmation: "secure-password-1"
      )
      expect(accept_res).to be_success
      expect(described_class.call(party: tenant_party, entity: entity, invited_by: landlord).failure.code).to eq(:already_active)
    end

    it "keeps access the tenant accepted while the resend was in flight" do
      raw_token = described_class.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]
      accept_after_loading_current_access(raw_token)

      result = described_class.call(party: tenant_party, entity: entity, invited_by: landlord)

      expect(result.failure.code).to eq(:already_active)
      # Specs share one connection, so the service's rollback also undoes the
      # acceptance here. What matters is that the row was not revoked or replaced.
      expect(TenantPortalAccess.where(party: tenant_party).sole).not_to be_revoked
    end

    it "keeps the raw invitation token out of the job logs and enqueued arguments" do
      log = StringIO.new
      original_logger = ActiveJob::Base.logger
      ActiveJob::Base.logger = ActiveSupport::Logger.new(log)
      enqueued_jobs.clear

      raw_token = described_class.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]

      expect(log.string).to include("Enqueued TenantPortalDeliveryJob")
      expect(log.string).not_to include(raw_token)

      enqueued = enqueued_jobs.last
      expect(enqueued).to be_present
      expect(enqueued[:args].to_json).not_to include(raw_token)

      ActionMailer::Base.deliveries.clear
      travel(2.hours) do
        perform_enqueued_jobs
      end
      mail = ActionMailer::Base.deliveries.last
      expect(mail.body.encoded).to include("/tenant/invitation?token=#{raw_token}")
    ensure
      ActiveJob::Base.logger = original_logger
    end
  end

  describe TenantPortal::AcceptInvitationService do
    it "creates a tenant-only user without provisioning a landlord entity and validates passwords" do
      raw_token = TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]

      expect(described_class.call(token: "missing").failure.code).to eq(:invalid_or_expired)
      expect(described_class.call(token: raw_token, password: "short", password_confirmation: "short").failure.code).to eq(:invalid_password)
      expect(described_class.call(token: raw_token, password: "long-password", password_confirmation: "different").failure.code).to eq(:password_mismatch)
      overlong = "a" * (ActiveModel::SecurePassword::MAX_PASSWORD_LENGTH_ALLOWED + 1)
      overlong_res = described_class.call(token: raw_token, password: overlong, password_confirmation: overlong)
      expect(overlong_res).to be_failure
      expect(overlong_res.failure.code).to eq(:invalid_password)
      expect(overlong_res.failure.error).to include("Password")
      expect(TenantPortalAccess.find_by_token(raw_token)).to be_acceptable

      result = described_class.call(token: raw_token, password: "long-password", password_confirmation: "long-password")
      expect(result).to be_success

      user = result.value!.data[:user]
      access = result.value!.data[:tenant_portal_access]
      expect(user.memberships).to be_empty
      expect(user.landlord?).to be(false)
      expect(user.tenant_portal_access?).to be(true)
      expect(user.accessible_tenant_tenancies).to contain_exactly(tenancy)
      expect(access.reload.token_digest).to be_nil
      expect(access).to be_active

      # Reusing the same token fails
      expect(described_class.call(token: raw_token, password: "long-password", password_confirmation: "long-password").failure.code).to eq(:invalid_or_expired)
    end

    it "guards existing accounts by requiring authentication or matching password" do
      existing = create(:user, email: "alice@example.com", password: "existing-password")
      raw_token = TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]

      wrong_pw = described_class.call(token: raw_token, password: "wrong-password")
      expect(wrong_pw.failure.code).to eq(:authentication_required)

      ok_pw = described_class.call(token: raw_token, password: "existing-password")
      expect(ok_pw).to be_success
      expect(ok_pw.value!.data[:user]).to eq(existing)
      expect(existing.landlord?).to be(true)
      expect(existing.tenant_portal_access?).to be(true)
    end

    it "links directly when signed in as the invited user" do
      existing = create(:user, email: "alice@example.com", password: "existing-password")
      raw_token = TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]

      res = described_class.call(token: raw_token, current_user: existing)
      expect(res).to be_success
      expect(res.value!.data[:user]).to eq(existing)
    end
  end

  describe TenantPortal::RevokeService do
    it "revokes access and destroys sessions only for tenant-only users without remaining portal access" do
      expect(described_class.call(party: tenant_party, entity: other_entity).failure.code).to eq(:not_found)
      expect(described_class.call(party: tenant_party, entity: entity).failure.code).to eq(:not_found)

      raw_token = TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]
      tenant_user = TenantPortal::AcceptInvitationService.call(
        token: raw_token, password: "tenant-password", password_confirmation: "tenant-password"
      ).value!.data[:user]
      create(:session, user: tenant_user, current_entity: nil)
      expect(tenant_user.sessions.count).to eq(1)

      res = described_class.call(party: tenant_party, entity: entity)
      expect(res).to be_success
      expect(res.value!.data[:tenant_portal_access].reload).to be_revoked
      expect(tenant_user.sessions.count).to eq(0)
      expect(tenant_user.tenant_portal_access?).to be(false)
    end

    it "signs out a tenant who accepted while the revocation was in flight" do
      raw_token = TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]
      tenant_user = create(:user, email: "alice@example.com", password: "tenant-password", skip_default_entity_provisioning: true)
      create(:session, user: tenant_user, current_entity: nil)
      accept_after_loading_current_access(raw_token)

      result = described_class.call(party: tenant_party, entity: entity)

      expect(result).to be_success
      expect(result.value!.data[:tenant_portal_access].user).to eq(tenant_user)
      expect(tenant_user.tenant_portal_access?).to be(false)
      expect(tenant_user.sessions.count).to eq(0)
    end

    it "keeps sessions alive when revoking portal access for a dual-role landlord user" do
      raw_token = TenantPortal::InviteService.call(
        party: tenant_party, entity: entity, invited_by: landlord, email: landlord.email
      ).value!.data[:raw_token]
      TenantPortal::AcceptInvitationService.call(token: raw_token, current_user: landlord)
      create(:session, user: landlord)
      expect(landlord.sessions.count).to eq(1)

      res = described_class.call(party: tenant_party, entity: entity)
      expect(res).to be_success
      expect(landlord.sessions.count).to eq(1)
    end
  end


  it "refuses an invitation that was revoked while the tenant was accepting it" do
    raw_token = TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]
    # The service reads the invitation, then the landlord revokes it before the
    # service locks the row.
    allow(TenantPortalAccess).to receive(:find_by_token).and_wrap_original do |original, *args|
      original.call(*args).tap { |access| TenantPortalAccess.where(id: access.id).update_all(revoked_at: Time.current, token_digest: nil) }
    end

    expect {
      result = TenantPortal::AcceptInvitationService.call(token: raw_token, password: "tenant-password", password_confirmation: "tenant-password")
      expect(result.failure.code).to eq(:invalid_or_expired)
    }.not_to change(User, :count)
    expect(TenantPortalAccess.where(party: tenant_party).sole.accepted_at).to be_nil
  end

  it "asks for the password when the account was created while the tenant was accepting" do
    raw_token = TenantPortal::InviteService.call(party: tenant_party, entity: entity, invited_by: landlord).value!.data[:raw_token]
    allow_any_instance_of(User).to receive(:save).and_raise(ActiveRecord::RecordNotUnique)

    result = TenantPortal::AcceptInvitationService.call(token: raw_token, password: "tenant-password", password_confirmation: "tenant-password")

    expect(result.failure.code).to eq(:authentication_required)
    expect(TenantPortalAccess.find_by_token(raw_token)).to be_acceptable
  end
end
