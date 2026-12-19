module Authentication
  extend ActiveSupport::Concern

  included do
    # @type self: singleton(ActionController::Base)
    before_action :require_authentication
    helper_method :authenticated?
  end

  class_methods do
    # @type method allow_unauthenticated_access: (**untyped options) -> untyped
    def allow_unauthenticated_access(**options)
      # @type self: singleton(ActionController::Base)
      skip_before_action :require_authentication, **options
    end
  end

  private
    def authenticated?
      resume_session
    end

    def require_authentication
      resume_session || request_authentication
    end

    def resume_session
      Current.session ||= find_session_by_cookie
    end

    def find_session_by_cookie
      session_id = cookies.signed[:session_id]
      return nil unless session_id

      session = Session.find_by(id: session_id)
      return nil unless session

      if session.expired?
        session.destroy
        cookies.delete(:session_id)
        return nil
      end

      session.touch_activity!
      session
    end

    def request_authentication
      session[:return_to_after_authenticating] = request.url
      redirect_to new_session_path
    end

    def after_authentication_url
      session.delete(:return_to_after_authenticating) || root_url
    end

    def start_new_session_for(user)
      user.sessions.create!(user_agent: request.user_agent, ip_address: request.remote_ip).tap do |session|
        Current.session = session
        cookies.signed[:session_id] = {
          value: session.id,
          expires: session.expires_at,
          httponly: true,
          same_site: :lax
        }
      end
    end

    def terminate_session
      Current.session&.destroy
      cookies.delete(:session_id)
    end
end
