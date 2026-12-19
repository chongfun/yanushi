class Session < ApplicationRecord
  ABSOLUTE_TTL = 30.days
  IDLE_TTL = 14.days
  ACTIVITY_TOUCH_INTERVAL = 1.hour

  belongs_to :user
  belongs_to :current_entity, class_name: "Entity", optional: true

  before_validation :set_default_expiration, on: :create

  def accounting_entity
    current_entity || user&.default_entity
  end

  def expired?(now = Time.current)
    exp = expires_at
    active_at = last_active_at

    exp.nil? || exp <= now || active_at.nil? || active_at <= now - IDLE_TTL
  end

  def touch_activity!(now = Time.current)
    active_at = last_active_at
    return if !active_at.nil? && active_at > now - ACTIVITY_TOUCH_INTERVAL

    update_column(:last_active_at, now)
  end

  private

    def set_default_expiration
      now = Time.current
      self.expires_at ||= (now + ABSOLUTE_TTL).in_time_zone
      self.last_active_at ||= now.in_time_zone
      self.current_entity ||= user&.default_entity
    end
end
