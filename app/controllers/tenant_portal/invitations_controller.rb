module TenantPortal
  class InvitationsController < ApplicationController
    layout "tenant_portal"
    allow_unauthenticated_access

    rate_limit to: 10, within: 3.minutes, only: %i[show update], unless: -> { Rails.env.test? }, with: -> {
      # @type self: ApplicationController
      redirect_to new_session_path, alert: "Try again later."
    }

    before_action :load_invitation

    def show
      access = @access
      unless access&.acceptable?
        return render :invalid, status: :gone
      end

      @existing_user = User.exists?(email: access.invited_email)
      @signed_in_as_invited = authenticated? && Current.user&.email == access.invited_email
    end

    def update
      access = @access
      unless access&.acceptable?
        return render :invalid, status: :gone
      end

      result = TenantPortal::AcceptInvitationService.call(
        token: params[:token],
        password: params[:password],
        password_confirmation: params[:password_confirmation],
        current_user: (authenticated? ? Current.user : nil)
      )

      if result.success?
        user = result.value!.data[:user]
        if Current.user&.id != user.id
          terminate_session if authenticated?
          start_new_session_for(user)
        end
        redirect_to tenant_root_path, notice: "Welcome to your tenant portal.", status: :see_other
      else
        @existing_user = User.exists?(email: access.invited_email)
        @signed_in_as_invited = authenticated? && Current.user&.email == access.invited_email
        flash.now[:alert] = result.failure.error
        status = result.failure.code == :invalid_or_expired ? :gone : :unprocessable_content
        render(result.failure.code == :invalid_or_expired ? :invalid : :show, status: status)
      end
    end

    private

      def load_invitation
        @access = TenantPortalAccess.find_by_token(params[:token])
      end
  end
end
