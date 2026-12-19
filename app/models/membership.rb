class Membership < ApplicationRecord
  ROLES = %w[
    owner
  ].freeze

  enum :role, ROLES.index_by(&:itself), prefix: false, validate: true

  belongs_to :user
  belongs_to :entity

  scope :ordered_default, -> { order(created_at: :asc, id: :asc) }

  validates :role, presence: true
  validates :user_id, uniqueness: { scope: :entity_id }

  before_destroy :prevent_removing_last_owner
  after_destroy_commit :disconnect_cable_subscriptions

  private

    def prevent_removing_last_owner
      return if destroyed_by_association&.active_record == Entity
      return unless owner?

      locked_entity = Entity.where(id: entity_id).lock.first
      return unless locked_entity

      unless locked_entity.memberships.where(role: "owner").where.not(id: id).exists?
        errors.add(:base, "Cannot remove the last owner of an entity")
        throw :abort
      end
    end

    def disconnect_cable_subscriptions
      user.sessions.find_each do |session|
        ActionCable.server.remote_connections.where(current_user: user, current_session: session).disconnect
      end
    rescue StandardError => e
      Rails.logger.error("Failed to disconnect ActionCable subscriptions for membership #{id}: #{e.class}: #{e.message}")
    end
end
