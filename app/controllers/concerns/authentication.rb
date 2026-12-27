module Authentication
  extend ActiveSupport::Concern

  included do
    # @type self: singleton(ActionController::Base)
    before_action :require_authentication
    before_action :resolve_current_entity
    helper_method :authenticated?, :current_entity, :current_membership
  end

  class_methods do
    # @type method allow_unauthenticated_access: (**ActionController::action_names options) -> void
    def allow_unauthenticated_access(**options)
      # @type self: singleton(ActionController::Base)
      skip_before_action :require_authentication, **options
      skip_before_action :resolve_current_entity, **options
    end
  end

  private
    def authenticated?
      resume_session.present?
    end

    def require_authentication
      resume_session || request_authentication
    end

    def resume_session
      Current.session ||= find_session_by_cookie
    end

    def resolve_current_entity
      session = Current.session
      return unless session

      scoped_entity_id = request.path_parameters[:entity_id]
      membership = if scoped_entity_id.present?
        session.user.memberships.includes(:entity).find_by!(entity_id: scoped_entity_id).tap do |resolved|
          if request.get? && !prefetch_request? && session.current_entity_id != resolved.entity_id
            session.update_column(:current_entity_id, resolved.entity_id)
          end
        end
      else
        session.resolve_default_membership!
      end

      Current.membership = membership
      Current.entity = membership&.entity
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
      session[:return_to_after_authenticating] = request.fullpath
      redirect_to new_session_path
    end

    def after_authentication_url
      return_to = session.delete(:return_to_after_authenticating)
      return return_to if safe_return_to_path?(return_to)

      if (entity_id = Current.session&.current_entity_id)
        dashboard_url(entity_id: entity_id)
      elsif Current.user&.tenant_portal_access?
        tenant_root_url
      else
        root_url
      end
    end

    def start_new_session_for(user)
      return_to = session[:return_to_after_authenticating]
      reset_session
      session[:return_to_after_authenticating] = return_to if safe_return_to_path?(return_to)

      user.sessions.create!(user_agent: request.user_agent, ip_address: request.remote_ip).tap do |session|
        Current.session = session
        Current.entity = session.current_entity
        Current.membership = user.memberships.find_by(entity_id: session.current_entity_id) if session.current_entity_id
        cookies.signed[:session_id] = {
          value: session.id,
          expires: session.expires_at,
          httponly: true,
          secure: Rails.env.production?,
          same_site: :lax
        }
      end
    end

    def terminate_session
      Current.session&.destroy
      Current.session = nil
      Current.entity = nil
      Current.membership = nil
      cookies.delete(:session_id)
      reset_session
    end

    def safe_return_to_path?(path)
      path.is_a?(String) && path.start_with?("/") && !path.start_with?("//")
    end

    def prefetch_request?
      [ request.headers["Sec-Purpose"], request.headers["X-Sec-Purpose"] ].any? do |value|
        value.to_s.include?("prefetch")
      end
    end
end
