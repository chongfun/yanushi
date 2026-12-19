require "rails_helper"

RSpec.describe Session, type: :model do
  include ActiveSupport::Testing::TimeHelpers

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
end
