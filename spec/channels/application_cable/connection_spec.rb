require "rails_helper"

RSpec.describe ApplicationCable::Connection, type: :channel do
  let(:user) { create(:user) }
  let(:session) { create(:session, user: user) }

  it "successfully connects with valid session cookie" do
    cookies.signed[:session_id] = session.id
    connect "/cable"
    expect(connection.current_user).to eq(user)
    expect(connection.current_session).to eq(session)
  end

  it "rejects connection without session cookie" do
    expect { connect "/cable" }.to have_rejected_connection
  end

  it "rejects connection with invalid session cookie" do
    cookies.signed[:session_id] = 999_999
    expect { connect "/cable" }.to have_rejected_connection
  end

  it "rejects connection and destroys session when expires_at has passed" do
    session.update_columns(expires_at: 1.minute.ago)
    cookies.signed[:session_id] = session.id

    expect { connect "/cable" }.to have_rejected_connection
    expect(Session.exists?(session.id)).to be(false)
  end

  it "rejects connection and destroys session when idle longer than IDLE_TTL" do
    session.update_columns(last_active_at: (Session::IDLE_TTL + 1.minute).ago)
    cookies.signed[:session_id] = session.id

    expect { connect "/cable" }.to have_rejected_connection
    expect(Session.exists?(session.id)).to be(false)
  end

  it "refreshes last_active_at when an active session connects after the touch interval" do
    stale_time = 2.hours.ago
    session.update_columns(last_active_at: stale_time)
    cookies.signed[:session_id] = session.id

    connect "/cable"
    expect(connection.current_user).to eq(user)
    expect(connection.current_session).to eq(session)
    expect(session.reload.last_active_at).to be > stale_time
  end
end
