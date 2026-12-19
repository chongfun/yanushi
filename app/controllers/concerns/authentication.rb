module Authentication
  extend ActiveSupport::Concern

  included do
    # @type self: singleton(ActionController::Base)
    before_action :require_authentication
    before_action :resolve_current_entity
    before_action :require_write_access, unless: :read_only_safe_request?
    helper_method :authenticated?, :current_entity, :current_membership, :can_write_entity?
  end

  class_methods do
    # @type method allow_unauthenticated_access: (**untyped options) -> untyped
    def allow_unauthenticated_access(**options)
      # @type self: singleton(ActionController::Base)
      skip_before_action :require_authentication, **options
      skip_before_action :resolve_current_entity, **options
      skip_before_action :require_write_access, **options
    end

    # @type method allow_read_only_access: (**untyped options) -> untyped
    def allow_read_only_access(**options)
      # @type self: singleton(ActionController::Base)
      skip_before_action :require_write_access, **options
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

    def resolve_current_entity
      session = Current.session
      return unless session

      user = session.user
      membership = if session.current_entity_id
        user.memberships.includes(:entity).find_by(entity_id: session.current_entity_id)
      end

      unless membership
        default_entity = user.default_entity
        membership = if default_entity
          user.memberships.includes(:entity).find_by(entity_id: default_entity.id)
        end
        membership ||= user.memberships.includes(:entity).order(:created_at, :id).first
        if membership
          session.update_column(:current_entity_id, membership.entity_id) if session.current_entity_id != membership.entity_id
        elsif session.current_entity_id.present?
          session.update_column(:current_entity_id, nil)
        end
      end

      Current.membership = membership
      Current.entity = membership&.entity
    end

    def read_only_safe_request?
      request.get? || request.head?
    end

    def can_write_entity?
      Current.membership&.can_write? || false
    end

    def require_write_access
      return unless Current.session
      return if can_write_entity?

      respond_to do |format|
        format.html { render plain: "You have read-only access to this entity.", status: :forbidden }
        format.turbo_stream { head :forbidden }
        format.json { render json: { error: "You have read-only access to this entity." }, status: :forbidden }
        format.any { head :forbidden }
      end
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
      Current.session = nil
      Current.entity = nil
      Current.membership = nil
      cookies.delete(:session_id)
    end
end
