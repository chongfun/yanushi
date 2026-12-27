module TenantPortal
  class InvitationsController < ApplicationController
    layout "tenant_portal"
    allow_unauthenticated_access

    rate_limit to: 10, within: 3.minutes, only: %i[show update], unless: -> { Rails.env.test? }, with: -> {
      # @type self: ApplicationController
      redirect_to new_session_path, alert: "Try again later."
    }

    before_action :set_no_store_cache_headers
    before_action :load_invitation

    # Names the form field each failure is about.
    ERROR_FIELDS = {
      invalid_password: :password,
      authentication_required: :password,
      password_mismatch: :password_confirmation
    }.freeze

    def show
      access = @access
      unless access&.acceptable?
        Rails.logger.warn("Invalid or expired tenant portal invitation attempt from #{request.remote_ip}")
        return render :invalid, status: :gone
      end

      prepare_form(access)
    end

    def update
      access = @access
      unless access&.acceptable?
        Rails.logger.warn("Invalid or expired tenant portal invitation attempt from #{request.remote_ip}")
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
      elsif result.failure.code == :invalid_or_expired
        render :invalid, status: :gone
      else
        prepare_form(access)
        @invite_error = invite_error_message(result.failure)
        @invite_error_field = ERROR_FIELDS[result.failure.code]
        render :show, status: :unprocessable_content
      end
    end

    private

      def prepare_form(access)
        @existing_user = User.exists?(email: access.invited_email)
        @signed_in_as_invited = authenticated? && Current.user&.email == access.invited_email
        @invited_addresses = access.party.tenancy_parties.where(role: "tenant")
                                   .includes(tenancy: { rentable_unit: :property })
                                   .filter_map { |participation| participation.tenancy.property&.address }.uniq
      end

      # The form already asks for the existing password, so a wrong one gets
      # its own message.
      def invite_error_message(failure)
        return failure.error.to_s unless failure.code == :authentication_required && params[:password].present?

        "That password is not correct. Try again."
      end

      def set_no_store_cache_headers
        response.headers["Cache-Control"] = "private, no-store"
      end

      def load_invitation
        @access = TenantPortalAccess.find_by_token(params[:token])
      end
  end
end
