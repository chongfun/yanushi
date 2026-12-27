class PasswordsController < ApplicationController
  allow_unauthenticated_access
  rate_limit to: 10, within: 3.minutes, only: %i[ create edit update ], unless: -> { Rails.env.test? }, with: -> {
    # @type self: ApplicationController
    redirect_to new_password_path, alert: "Try again later."
  }
  before_action :set_no_store_cache_headers, only: %i[ edit update ]
  before_action :set_user_by_token, only: %i[ edit update ]

  def new
  end

  def create
    if user = User.find_by(email: params[:email])
      PasswordsMailer.reset(user).deliver_later
    end

    respond_to do |format|
      format.turbo_stream do
        flash.now[:notice] = "Password reset instructions sent (if user with that email address exists)."
        render turbo_stream: turbo_stream.append("flash-messages", partial: "shared/toast", locals: { type: "notice", message: flash.now[:notice] })
      end
      format.html { redirect_to new_session_path, notice: "Password reset instructions sent (if user with that email address exists)." }
    end
  end

  def edit
  end

  def update
    if reset_password
      @user.sessions.destroy_all
      redirect_to new_session_path, notice: "Password has been reset."
    else
      message = "#{@user.errors.full_messages.to_sentence}."
      respond_to do |format|
        format.turbo_stream do
          flash.now[:alert] = message
          render turbo_stream: turbo_stream.append("flash-messages", partial: "shared/toast", locals: { type: "alert", message: flash.now[:alert] })
        end
        format.html do
          flash.now[:alert] = message
          render :edit, status: :unprocessable_content
        end
      end
    end
  end

  private
    # has_secure_password ignores an empty password, so the update would succeed
    # without changing anything.
    def reset_password
      attributes = params.permit(:password, :password_confirmation) # : form_fields
      if attributes[:password].blank?
        @user.errors.add(:password, :blank)
        return false
      end

      @user.update(password: attributes[:password], password_confirmation: attributes[:password_confirmation].to_s)
    end

    def set_no_store_cache_headers
      response.headers["Cache-Control"] = "private, no-store"
    end

    def set_user_by_token
      @user = User.find_by_password_reset_token!(params[:token])
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      Rails.logger.warn("Invalid or expired password reset token from #{request.remote_ip}")
      redirect_to new_password_path, alert: "Password reset link is invalid or has expired."
    end
end
