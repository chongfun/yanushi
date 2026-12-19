class User < ApplicationRecord
  has_secure_password
  has_many :sessions, dependent: :destroy
  has_many :memberships, dependent: :destroy
  has_many :entities, through: :memberships

  validates :email, presence: true, uniqueness: true
  validates :password_digest, presence: true

  normalizes :email, with: ->(e) { e.strip.downcase }

  before_destroy :prevent_orphaning_entities, prepend: true
  after_create :provision_default_entity

  def default_entity
    memberships.includes(:entity)
               .order(Arel.sql("CASE role WHEN 'owner' THEN 0 ELSE 1 END, memberships.created_at ASC, memberships.id ASC"))
               .first
               &.entity
  end

  private

    def provision_default_entity
      return if memberships.exists?

      entity = Entity.create!(name: "Personal", entity_type: "individual", timezone: "UTC")
      memberships.create!(entity: entity, role: "owner")
    end

    def prevent_orphaning_entities
      memberships.where(role: "owner").order(:entity_id).each do |membership|
        locked_entity = Entity.where(id: membership.entity_id).lock.first
        next unless locked_entity
        next if locked_entity.memberships.where(role: "owner").where.not(user_id: id).exists?

        errors.add(:base, "Cannot delete user who is the sole owner of an entity")
        throw :abort
      end
    end
end
