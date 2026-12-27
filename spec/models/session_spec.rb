require "rails_helper"

RSpec.describe Session, type: :model do
  describe "expiration defaults" do
    it "sets expires_at and last_active_at on create" do
      travel_to Time.utc(2026, 12, 18, 12, 0, 0) do
        session = create(:session)

        expect(session.expires_at).to eq(Time.utc(2026, 12, 18, 12, 0, 0) + Session::ABSOLUTE_TTL)
        expect(session.last_active_at).to eq(Time.utc(2026, 12, 18, 12, 0, 0))
        expect(session.expired?).to be(false)
      end
    end
  end

  describe "#expired?" do
    it "returns true when expires_at has passed" do
      session = create(:session, expires_at: 1.minute.ago, last_active_at: Time.current)
      expect(session.expired?).to be(true)
    end

    it "returns true when idle longer than IDLE_TTL" do
      session = create(:session, expires_at: 10.days.from_now, last_active_at: (Session::IDLE_TTL + 1.minute).ago)
      expect(session.expired?).to be(true)
    end

    it "returns false when within both absolute and idle windows" do
      session = create(:session, expires_at: 1.day.from_now, last_active_at: (Session::IDLE_TTL - 1.minute).ago)
      expect(session.expired?).to be(false)
    end

    it "fails closed when expires_at or last_active_at is nil" do
      expect(Session.new(expires_at: nil, last_active_at: Time.current).expired?).to be(true)
      expect(Session.new(expires_at: 1.day.from_now, last_active_at: nil).expired?).to be(true)
    end
  end

  describe "#touch_activity!" do
    it "does not update last_active_at within ACTIVITY_TOUCH_INTERVAL" do
      now = Time.utc(2026, 12, 18, 12, 0, 0)
      initial = now - 30.minutes
      session = create(:session, last_active_at: initial, expires_at: now + 10.days)

      session.touch_activity!(now)
      expect(session.reload.last_active_at).to eq(initial)
    end

    it "updates last_active_at once ACTIVITY_TOUCH_INTERVAL has elapsed" do
      now = Time.utc(2026, 12, 18, 12, 0, 0)
      initial = now - 2.hours
      session = create(:session, last_active_at: initial, expires_at: now + 10.days)

      session.touch_activity!(now)
      expect(session.reload.last_active_at).to eq(now)
    end
  end

  describe "#resolve_default_membership!" do
    it "returns the membership for current_entity_id when the user belongs to it" do
      user = create(:user)
      session = user.sessions.create!(user_agent: "RSpec", ip_address: "127.0.0.1")

      resolved = session.resolve_default_membership!

      expect(resolved).to eq(user.memberships.find_by!(entity: user.default_entity))
    end

    it "resolves and persists the fallback membership when current_entity_id is nil" do
      user = create(:user)
      session = user.sessions.create!(user_agent: "RSpec", ip_address: "127.0.0.1")
      session.update_column(:current_entity_id, nil)

      resolved = session.resolve_default_membership!

      expect(resolved.entity).to eq(user.default_entity)
      expect(session.reload.current_entity_id).to eq(user.default_entity.id)
    end

    it "falls back when current_entity_id references a non-member entity" do
      user = create(:user)
      other_entity = create(:entity)
      session = user.sessions.create!(user_agent: "RSpec", ip_address: "127.0.0.1", current_entity: other_entity)

      resolved = session.resolve_default_membership!

      expect(resolved.entity).to eq(user.default_entity)
      expect(session.reload.current_entity_id).to eq(user.default_entity.id)
    end

    it "clears current_entity_id and returns nil when user has no memberships" do
      user = create(:user)
      other_entity = create(:entity)
      Membership.where(user: user).delete_all
      session = user.sessions.create!(user_agent: "RSpec", ip_address: "127.0.0.1")
      expect(session.current_entity_id).to be_nil

      expect(session.resolve_default_membership!).to be_nil
      expect(session.reload.current_entity_id).to be_nil

      session.update_column(:current_entity_id, other_entity.id)
      expect(session.resolve_default_membership!).to be_nil
      expect(session.reload.current_entity_id).to be_nil
    end
  end

  describe "ActionCable disconnect on destroy" do
    it "disconnects remote ActionCable connections identified by the destroyed session" do
      session = create(:session)
      remote_connections = instance_double(ActionCable::RemoteConnections)
      scoped = instance_double(ActionCable::RemoteConnections::RemoteConnection)
      allow(ActionCable.server).to receive(:remote_connections).and_return(remote_connections)
      expect(remote_connections).to receive(:where).with(current_user: session.user, current_session: session).and_return(scoped)
      expect(scoped).to receive(:disconnect)

      expect { session.destroy! }.to change(Session, :count).by(-1)
    end

    it "logs and finishes destroying all sessions when ActionCable disconnect fails" do
      user = create(:user)
      create(:session, user: user)
      create(:session, user: user)

      allow(ActionCable.server).to receive(:remote_connections).and_raise(StandardError, "cable down")
      expect(Rails.logger).to receive(:error).with(/Failed to disconnect ActionCable subscriptions for session/).twice

      expect {
        user.sessions.destroy_all
      }.to change { user.sessions.count }.from(2).to(0)
    end
  end
end
