module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user, :current_session

    def connect
      set_current_user || reject_unauthorized_connection
    end

    private
      def set_current_user
        session_id = cookies.signed[:session_id]
        return nil unless session_id

        session = Session.find_by(id: session_id)
        return nil unless session

        if session.expired?
          session.destroy
          return nil
        end

        session.touch_activity!
        self.current_session = session
        self.current_user = session.user
      end
  end
end
