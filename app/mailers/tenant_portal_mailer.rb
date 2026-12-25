class TenantPortalMailer < ApplicationMailer
  self.delivery_job = TenantPortalDeliveryJob

  def invitation(access, raw_token)
    @access = access
    @party = access.party
    @entity = access.entity
    @invite_url = tenant_invitation_url(token: raw_token)
    mail subject: "You're invited to the #{@entity.landlord_name} tenant portal", to: access.invited_email
  end
end
