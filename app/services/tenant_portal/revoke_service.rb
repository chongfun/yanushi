module TenantPortal
  class RevokeService
    def self.call(party:, entity:)
      new(party: party, entity: entity).call
    end

    def initialize(party:, entity:)
      @party = party
      @entity = entity
    end

    def call
      return ServiceResult.failure(error: "Party was not found", code: :not_found) unless party && entity && party.entity_id == entity.id

      access = nil # : TenantPortalAccess?
      revoked_user = nil # : User?
      failure_result = nil # : Dry::Monads::Result::Failure?

      party.with_lock do
        current = party.current_tenant_portal_access
        unless current
          failure_result = ServiceResult.failure(error: "No active or pending tenant portal access found.", code: :not_found)
          raise ActiveRecord::Rollback
        end

        # Accepting locks only the access row, so re-read it under its own lock
        # to see the user of an invitation accepted a moment ago.
        current.lock!
        revoked_user = current.user
        current.update!(revoked_at: Time.current, token_digest: nil)
        access = current
      end

      return failure_result if failure_result

      if revoked_user && !revoked_user.landlord? && !revoked_user.tenant_portal_access?
        revoked_user.sessions.destroy_all
      end

      ServiceResult.success({ tenant_portal_access: access })
    end

    private

      attr_reader :party, :entity
  end
end
