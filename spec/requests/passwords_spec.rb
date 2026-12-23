require 'rails_helper'

RSpec.describe "Passwords", type: :request do
  include ActiveJob::TestHelper

  let!(:user) { create(:user) }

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
    it "renders successful edit form with valid token" do
      token = user.password_reset_token
      get edit_password_path(token)
      expect(response).to be_successful
      expect(response.body).to include("Use at least 8 characters.", 'minlength="8"')
    end

    it "redirects to new password path with invalid token" do
      get edit_password_path("invalid_token")
      expect(response).to redirect_to(new_password_path)
      follow_redirect!
      expect(response.body).to include("Password reset link is invalid")
    end
  end

  describe "PUT /update" do
    it "resets password with matching password confirmation and disconnects existing sessions" do
      active_session = create(:session, user: user)
      remote_connections = double("remote_connections")
      scoped = double("scoped_connections")
      allow(ActionCable.server).to receive(:remote_connections).and_return(remote_connections)
      expect(remote_connections).to receive(:where).with(current_user: user, current_session: active_session).and_return(scoped)
      expect(scoped).to receive(:disconnect)

      token = user.password_reset_token
      expect {
        put password_path(token), params: { password: "newpassword", password_confirmation: "newpassword" }
      }.to change { user.reload.password_digest }
       .and change { user.sessions.count }.to(0)

      expect(response).to redirect_to(new_session_path)
      follow_redirect!
      expect(response.body).to include("Password has been reset")
    end

    it "does not reset password with mismatched passwords" do
      token = user.password_reset_token
      expect {
        put password_path(token), params: { password: "newpassword", password_confirmation: "mismatch" }
      }.not_to change { user.reload.password_digest }

      expect(response).to redirect_to(edit_password_path(token))
      follow_redirect!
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
          put password_path(token), params: params
        }.not_to change { [ user.reload.password_digest, user.sessions.count ] }

        expect(response).to redirect_to(edit_password_path(token))
        follow_redirect!
        expect(response.body).to include(ERB::Util.html_escape(message))

        put password_path(token), params: params, as: :turbo_stream
        expect(response.body).to include(ERB::Util.html_escape(message))
      end
    end

    it "accepts a password of exactly the minimum length" do
      put password_path(user.password_reset_token), params: { password: "newpass8", password_confirmation: "newpass8" }

      expect(response).to redirect_to(new_session_path)
      expect(user.reload.authenticate("newpass8")).to be_truthy
    end

    it "does not reset password and renders turbo_stream error on mismatch" do
      token = user.password_reset_token
      expect {
        put password_path(token), params: { password: "newpassword", password_confirmation: "mismatch" }, as: :turbo_stream
      }.not_to change { user.reload.password_digest }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("turbo-stream")
      expect(response.body).to include("flash-messages")
    end
  end
end
