class User < ApplicationRecord
  has_secure_password
  has_many :sessions, dependent: :destroy
  has_many :memberships, dependent: :destroy
  has_many :entities, through: :memberships

  validates :email, presence: true, uniqueness: true
  validates :password_digest, presence: true
  validates :timezone, presence: true
  validate :timezone_must_be_valid

  normalizes :email, with: ->(e) { e.strip.downcase }
  normalizes :timezone, with: ->(tz) { tz.to_s.strip.presence || "UTC" }

  after_create :provision_default_entity

  def default_entity
    entities.order(:id).first
  end

  private

    def provision_default_entity
      return if memberships.exists?

      entity = Entity.create!(name: "Personal", entity_type: "individual", timezone: timezone)
      memberships.create!(entity: entity, role: "owner")
    end

    def timezone_must_be_valid
      return if timezone.blank?
      return if ActiveSupport::TimeZone[timezone].present?

      errors.add(:timezone, "is not a recognized time zone")
    end
end
