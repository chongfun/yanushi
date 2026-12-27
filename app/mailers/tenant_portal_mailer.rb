class TenantPortalMailer < ApplicationMailer
  self.delivery_job = TenantPortalDeliveryJob

  def invitation(access, raw_token = nil, encrypted_token: nil)
    token = raw_token.presence || TenantPortalAccess.decrypt_delivery_token(encrypted_token)
    raise ArgumentError, "Missing or expired invitation delivery token" if token.blank?

    @access = access
    @party = access.party
    @entity = access.entity
    @invite_url = tenant_invitation_url(token: token)
    mail subject: "You're invited to the #{@entity.landlord_name} tenant portal", to: access.invited_email
  end
end
