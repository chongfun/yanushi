require "rails_helper"

RSpec.describe "Sessions", type: :request do
  let!(:user) { create(:user) }

  describe "GET /new" do
    it "renders a successful response" do
      get new_session_path
      expect(response).to be_successful
    end
  end

  describe "POST /create" do
    context "with valid credentials" do
      it "redirects to default entity dashboard and sets session cookie" do
        post session_path, params: { email: user.email, password: "password" }
        expect(response).to redirect_to(dashboard_path(entity_id: user.default_entity.id))
        expect(cookies[:session_id]).to be_present
      end

      it "redirects to stored return_to path after authentication" do
        get properties_url
        expect(response).to redirect_to(new_session_path)

        post session_path, params: { email: user.email, password: "password" }
        expect(response).to redirect_to(properties_path)
      end

      it "redirects to root_url when user has no memberships" do
        Membership.where(user: user).delete_all

        post session_path, params: { email: user.email, password: "password" }
        expect(response).to redirect_to(root_url)
      end
    end

    context "with invalid credentials" do
      it "shows the form again with the error in it and does not set session cookie" do
        post session_path, params: { email: user.email, password: "wrong" }

        expect(response).to have_http_status(:unprocessable_content)
        expect(cookies[:session_id]).to be_nil

        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css("form [role='alert']").text.strip).to eq("Try another email address or password.")
        expect(doc.css("#flash-messages [role='alert']")).to be_empty
        expect(doc.at_css("#email")["value"]).to eq(user.email)
      end

      it "logs a warning without credentials on failed sign-in" do
        log = StringIO.new
        original_logger = Rails.logger
        Rails.logger = ActiveSupport::Logger.new(log)

        post session_path, params: { email: user.email, password: "wrong-secret-password" }

        expect(response).to have_http_status(:unprocessable_content)
        expect(log.string).to include("Failed sign-in attempt")
        expect(log.string).not_to include("wrong-secret-password")
      ensure
        Rails.logger = original_logger
      end

      it "answers a Turbo form submit with the same page, not a toast" do
        post session_path, params: { email: user.email, password: "wrong" }, as: :turbo_stream

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.media_type).to eq("text/html")
        expect(response.body).not_to include("turbo-stream")
      end
    end
  end

  describe "DELETE /destroy" do
    it "signs out and redirects to new session path" do
      session = sign_in_as(user)
      remote_connections = instance_double(ActionCable::RemoteConnections)
      scoped = instance_double(ActionCable::RemoteConnections::RemoteConnection)
      allow(ActionCable.server).to receive(:remote_connections).and_return(remote_connections)
      expect(remote_connections).to receive(:where).with(current_user: user, current_session: session).and_return(scoped)
      expect(scoped).to receive(:disconnect)

      delete session_path
      expect(response).to redirect_to(new_session_path)
      expect(cookies[:session_id]).to be_blank
    end

    it "handles sign out when unauthenticated" do
      delete session_path
      expect(response).to redirect_to(new_session_path)
    end
  end

  describe "session expiration" do
    it "rejects and destroys an expired session (absolute TTL)" do
      session = sign_in_as(user)
      session.update_columns(expires_at: 1.minute.ago)

      get dashboard_path(entity_id: user.default_entity.id)
      expect(response).to redirect_to(new_session_path)
      expect(cookies[:session_id]).to be_blank
      expect(Session.exists?(session.id)).to be(false)
    end

    it "rejects and destroys an idle expired session (idle TTL)" do
      session = sign_in_as(user)
      session.update_columns(last_active_at: (Session::IDLE_TTL + 1.minute).ago)

      get dashboard_path(entity_id: user.default_entity.id)
      expect(response).to redirect_to(new_session_path)
      expect(cookies[:session_id]).to be_blank
      expect(Session.exists?(session.id)).to be(false)
    end

    it "refreshes last_active_at for an active session after the touch interval" do
      session = sign_in_as(user)
      stale_time = 2.hours.ago
      session.update_columns(last_active_at: stale_time)

      get dashboard_path(entity_id: user.default_entity.id)
      expect(response).to have_http_status(:ok)
      expect(session.reload.last_active_at).to be > stale_time
    end
  end
end
