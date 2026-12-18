class ApplicationController < ActionController::Base
  include Authentication
  around_action :set_time_zone
  allow_browser versions: :modern
  stale_when_importmap_changes

  private
    def set_time_zone(&block)
      tz = Current.user&.timezone.presence
      if tz && ActiveSupport::TimeZone[tz]
        Time.use_zone(tz, &block)
      else
        yield
      end
    end

    def authenticated_user
      current_session = Current.session
      raise ActionController::RoutingError, "Authentication required" unless current_session

      current_session.user
    end
end
