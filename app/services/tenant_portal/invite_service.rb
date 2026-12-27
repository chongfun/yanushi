module TenantPortal
  class InviteService
    def self.call(...)
      new(...).call
    end

    def initialize(party:, entity:, invited_by:, email: nil)
      @party = party
      @entity = entity
      @invited_by = invited_by
      @raw_email = email
    end

    def call
      return ServiceResult.failure(error: "Party was not found", code: :not_found) unless party && entity && party.entity_id == entity.id
      return ServiceResult.failure(error: "Only a party with a tenant role on a tenancy can be invited to the tenant portal.", code: :not_a_tenant) unless party.tenant_on_any_tenancy?

      normalized_email = (raw_email.presence || party.email_address).to_s.strip.downcase
      if normalized_email.blank? || !normalized_email.match?(URI::MailTo::EMAIL_REGEXP)
        return ServiceResult.failure(error: "A valid email address is required to send an invitation.", code: :invalid_email)
      end

      access = nil # : TenantPortalAccess?
      raw_token = nil # : String?
      failure_result = nil # : ServiceResult::failed?

      party.with_lock do
        current = party.current_tenant_portal_access
        # Accepting locks only the access row, so re-read it under its own lock:
        # an invitation accepted a moment ago must not be replaced as pending.
        current&.lock!
        if current&.active?
          failure_result = ServiceResult.failure(
            error: "This tenant already has active portal access. Revoke access first to send a new invitation.",
            code: :already_active
          )
          raise ActiveRecord::Rollback
        end

        if current
          current.update_columns(revoked_at: Time.current, token_digest: nil)
        end

        now = Time.current
        token = SecureRandom.urlsafe_base64(32)
        created = TenantPortalAccess.create!(
          entity: entity,
          party: party,
          invited_by_user: invited_by,
          invited_email: normalized_email,
          token_digest: TenantPortalAccess.digest_token(token),
          invited_at: now,
          expires_at: now + TenantPortalAccess::INVITATION_TTL
        )
        access = created
        raw_token = token
      end

      return failure_result if failure_result

      if (created_access = access) && (token = raw_token)
        encrypted_token = TenantPortalAccess.encrypt_delivery_token(token, expires_at: created_access.expires_at)
        TenantPortalMailer.invitation(created_access, encrypted_token: encrypted_token).deliver_later
        ServiceResult.success({ tenant_portal_access: created_access, raw_token: token }) #$ data
      else
        ServiceResult.failure(error: "Failed to create tenant portal invitation.", code: :invite_failed)
      end
    end

    private

      attr_reader :party, :entity, :invited_by, :raw_email
  end
end
