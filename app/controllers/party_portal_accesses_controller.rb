class PartyPortalAccessesController < ApplicationController
  before_action :set_party

  def create
    result = TenantPortal::InviteService.call(
      party: @party,
      entity: current_entity,
      invited_by: authenticated_user,
      email: params[:email]
    )

    if result.success?
      raw_token = result.value!.data[:raw_token]
      flash[:tenant_invite_url] = tenant_invitation_url(token: raw_token)
      redirect_to party_path(@party), notice: "Tenant portal invitation sent.", status: :see_other
    else
      redirect_to party_path(@party), alert: result.failure.error, status: :see_other
    end
  end

  def destroy
    result = TenantPortal::RevokeService.call(
      party: @party,
      entity: current_entity
    )

    if result.success?
      redirect_to party_path(@party), notice: "Tenant portal access revoked.", status: :see_other
    else
      redirect_to party_path(@party), alert: result.failure.error, status: :see_other
    end
  end

  private

    def set_party
      @party = current_entity.parties.find(params.expect(:party_id))
    end
end
