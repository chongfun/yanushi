require "rails_helper"

RSpec.describe TenantPortalAccess, type: :model do
  include ActiveSupport::Testing::TimeHelpers
  let(:entity) { create(:entity) }
  let(:other_entity) { create(:entity) }
  let(:party) { create(:party, entity: entity, email_address: "alice@example.com") }
  let(:foreign_party) { create(:party, entity: other_entity) }

  describe "validations and normalization" do
    it "normalizes invited_email and validates associations, expiry, and accepted user requirement" do
      access = described_class.new(
        entity: entity,
        party: party,
        invited_email: "  Alice@Example.COM ",
        invited_at: Time.current,
        expires_at: 7.days.from_now,
        token_digest: described_class.digest_token("abc123")
      )
      expect(access).to be_valid
      expect(access.invited_email).to eq("alice@example.com")
      expect(access.accounting_entity).to eq(entity)

      cross_entity = described_class.new(
        entity: entity,
        party: foreign_party,
        invited_email: "bob@example.com",
        invited_at: Time.current,
        expires_at: 7.days.from_now
      )
      expect(cross_entity).not_to be_valid
      expect(cross_entity.errors[:party]).to include("must belong to the same entity")

      bad_expiry = described_class.new(
        entity: entity,
        party: party,
        invited_email: "alice@example.com",
        invited_at: Time.current,
        expires_at: 1.hour.ago
      )
      expect(bad_expiry).not_to be_valid
      expect(bad_expiry.errors[:expires_at]).to include("must be after invited time")

      accepted_without_user = described_class.new(
        entity: entity,
        party: party,
        invited_email: "alice@example.com",
        invited_at: Time.current,
        expires_at: 7.days.from_now,
        accepted_at: Time.current
      )
      expect(accepted_without_user).not_to be_valid
      expect(accepted_without_user.errors[:user]).to include("is required once accepted")
    end
  end

  describe "token lookup and status predicates" do
    it "digests tokens, finds by raw token, and reports statuses accurately" do
      raw = "sample-raw-token"
      pending = create(:tenant_portal_access, entity: entity, party: party, token_digest: described_class.digest_token(raw))

      expect(described_class.find_by_token("")).to be_nil
      expect(described_class.find_by_token("wrong")).to be_nil
      expect(described_class.find_by_token(raw)).to eq(pending)
      expect(pending.status).to eq(:pending)
      expect(pending).to be_pending
      expect(pending).to be_acceptable
      expect(pending).not_to be_expired
      expect(pending).not_to be_active
      expect(pending).not_to be_revoked

      expired = create(:tenant_portal_access, :expired, entity: entity, party: create(:party, entity: entity))
      expect(expired.status).to eq(:expired)
      expect(expired).to be_expired
      expect(expired).not_to be_acceptable

      active = create(:tenant_portal_access, :accepted, entity: entity, party: create(:party, entity: entity))
      expect(active.status).to eq(:active)
      expect(active).to be_active
      expect(active).not_to be_pending
      expect(active).not_to be_expired

      revoked = create(:tenant_portal_access, :revoked, entity: entity, party: create(:party, entity: entity))
      expect(revoked.status).to eq(:revoked)
      expect(revoked).to be_revoked
      expect(revoked).not_to be_acceptable
    end
  end


  it "encrypts delivery tokens aligned to invitation expiry and rejects tampered or expired tokens" do
    encrypted = described_class.encrypt_delivery_token("raw-delivery-token")
    expect(encrypted).not_to include("raw-delivery-token")
    expect(described_class.decrypt_delivery_token(encrypted)).to eq("raw-delivery-token")
    expect(described_class.decrypt_delivery_token("#{encrypted}tampered")).to be_nil
    expect(described_class.decrypt_delivery_token("")).to be_nil

    travel(2.hours) do
      expect(described_class.decrypt_delivery_token(encrypted)).to eq("raw-delivery-token")
    end

    travel(described_class::INVITATION_TTL + 1.minute) do
      expect(described_class.decrypt_delivery_token(encrypted)).to be_nil
    end

    explicit_expiry = 3.hours.from_now
    custom = described_class.encrypt_delivery_token("custom-token", expires_at: explicit_expiry)
    travel(2.hours) do
      expect(described_class.decrypt_delivery_token(custom)).to eq("custom-token")
    end
    travel(3.hours + 1.minute) do
      expect(described_class.decrypt_delivery_token(custom)).to be_nil
    end
  end

  it "asks for what is missing instead of failing on an incomplete record" do
    access = described_class.new(invited_email: "alice@example.com")

    expect(access).not_to be_valid
    expect(access.errors.attribute_names).to include(:entity, :party, :invited_at, :expires_at)
  end
end
