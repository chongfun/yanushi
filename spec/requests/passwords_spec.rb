require 'rails_helper'

RSpec.describe "Passwords", type: :request do
  include ActiveJob::TestHelper

  let!(:user) { create(:user) }

  describe "rate limiting callback order" do
    it "runs rate_limit before set_user_by_token so invalid tokens consume the limit" do
      callbacks = PasswordsController._process_action_callbacks.select { |cb| cb.kind == :before }
      token_index = callbacks.index { |cb| cb.filter == :set_user_by_token }
      rate_limit_index = callbacks.index { |cb| cb.filter.is_a?(Proc) && cb.filter.source_location&.first&.include?("rate_limiting.rb") }

      expect(rate_limit_index).not_to be_nil
      expect(token_index).not_to be_nil
      expect(rate_limit_index).to be < token_index
    end
  end

  describe "GET /new" do
    it "renders a successful response" do
      get new_password_path
      expect(response).to be_successful
    end
  end

  describe "POST /create" do
    it "enqueues reset email for existing user and redirects to login" do
      expect {
        post passwords_path, params: { email: user.email }
      }.to have_enqueued_mail(PasswordsMailer, :reset).with(user)

      expect(response).to redirect_to(new_session_path)
      follow_redirect!
      expect(response.body).to include("Password reset instructions sent")
    end

    it "enqueues reset email for existing user and renders turbo_stream" do
      expect {
        post passwords_path, params: { email: user.email }, as: :turbo_stream
      }.to have_enqueued_mail(PasswordsMailer, :reset).with(user)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("turbo-stream")
      expect(response.body).to include("flash-messages")
    end

    it "redirects but does not enqueue email for missing user" do
      expect {
        post passwords_path, params: { email: "missing@example.com" }
      }.not_to have_enqueued_mail(PasswordsMailer, :reset)

      expect(response).to redirect_to(new_session_path)
      follow_redirect!
      expect(response.body).to include("Password reset instructions sent")
    end
  end

  describe "GET /edit" do
    it "renders successful edit form with valid token and no-store cache headers" do
      token = user.password_reset_token
      get edit_password_path(token: token)
      expect(response).to be_successful
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.body).to include("Use at least 8 characters.", 'minlength="8"')
      expect(response.body).to include(%(name="token"), %(value="#{token}"))
    end

    it "keeps the password reset token out of the request log" do
      token = user.password_reset_token
      log = StringIO.new
      original_logger = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(log)

      get edit_password_path(token: token)

      expect(response).to be_successful
      expect(log.string).to include('Started GET "/password/edit?token=[FILTERED]"')
      expect(log.string).not_to include(token)
    ensure
      Rails.logger = original_logger
    end

    it "redirects to new password path and logs a warning with invalid token" do
      log = StringIO.new
      original_logger = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(log)

      get edit_password_path(token: "invalid_token")

      expect(response).to redirect_to(new_password_path)
      expect(log.string).to include("Invalid or expired password reset token")
      follow_redirect!
      expect(response.body).to include("Password reset link is invalid")
    ensure
      Rails.logger = original_logger
    end
  end

  describe "PUT /update" do
    it "resets password with matching password confirmation and disconnects existing sessions" do
      active_session = create(:session, user: user)
      remote_connections = instance_double(ActionCable::RemoteConnections)
      scoped = instance_double(ActionCable::RemoteConnections::RemoteConnection)
      allow(ActionCable.server).to receive(:remote_connections).and_return(remote_connections)
      expect(remote_connections).to receive(:where).with(current_user: user, current_session: active_session).and_return(scoped)
      expect(scoped).to receive(:disconnect)

      token = user.password_reset_token
      expect {
        put password_path, params: { token: token, password: "newpassword", password_confirmation: "newpassword" }
      }.to change { user.reload.password_digest }
       .and change { user.sessions.count }.to(0)

      expect(response).to redirect_to(new_session_path)
      follow_redirect!
      expect(response.body).to include("Password has been reset")
    end

    it "does not reset password with mismatched passwords and renders edit without leaking token in Location" do
      token = user.password_reset_token
      expect {
        put password_path, params: { token: token, password: "newpassword", password_confirmation: "mismatch" }
      }.not_to change { user.reload.password_digest }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Location"]).to be_nil
      expect(response.body).to include(ERB::Util.html_escape("Password confirmation doesn't match Password."))
    end

    {
      "a short password" => [ { password: "short12", password_confirmation: "short12" }, "Password must be at least 8 characters." ],
      "an empty password" => [ { password: "", password_confirmation: "" }, "Password can't be blank." ],
      "a missing password" => [ {}, "Password can't be blank." ],
      "a missing confirmation" => [ { password: "newpassword" }, "Password confirmation doesn't match Password." ]
    }.each do |description, (params, message)|
      it "rejects #{description}, says why, and keeps sessions" do
        create(:session, user: user)
        token = user.password_reset_token
        expect {
          put password_path, params: params.merge(token: token)
        }.not_to change { [ user.reload.password_digest, user.sessions.count ] }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect(response.body).to include(ERB::Util.html_escape(message))

        put password_path, params: params.merge(token: token), as: :turbo_stream
        expect(response.body).to include(ERB::Util.html_escape(message))
      end
    end

    it "accepts a password of exactly the minimum length" do
      put password_path, params: { token: user.password_reset_token, password: "newpass8", password_confirmation: "newpass8" }

      expect(response).to redirect_to(new_session_path)
      expect(user.reload.authenticate("newpass8")).to be_truthy
    end

    it "does not reset password and renders turbo_stream error on mismatch" do
      token = user.password_reset_token
      expect {
        put password_path, params: { token: token, password: "newpassword", password_confirmation: "mismatch" }, as: :turbo_stream
      }.not_to change { user.reload.password_digest }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("turbo-stream")
      expect(response.body).to include("flash-messages")
    end
  end
end
