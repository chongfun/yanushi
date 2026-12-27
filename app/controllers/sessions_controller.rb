class SessionsController < ApplicationController
  allow_unauthenticated_access only: %i[ new create ]
  rate_limit to: 10, within: 3.minutes, only: :create, unless: -> { Rails.env.test? }, with: -> {
    # @type self: ApplicationController
    redirect_to new_session_path, alert: "Try again later."
  }

  def new
  end

  def create
    if user = User.authenticate_by(params.permit(:email, :password))
      start_new_session_for user
      redirect_to after_authentication_url
    else
      Rails.logger.warn("Failed sign-in attempt from #{request.remote_ip}")
      @sign_in_error = "Try another email address or password."
      render :new, formats: [ :html ], content_type: "text/html", status: :unprocessable_content
    end
  end

  def destroy
    terminate_session
    redirect_to new_session_path, status: :see_other
  end
end
