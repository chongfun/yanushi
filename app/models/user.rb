class User < ApplicationRecord
  MIN_PASSWORD_LENGTH = 8

  has_secure_password
  has_many :sessions, dependent: :destroy
  has_many :memberships, dependent: :destroy
  has_many :entities, through: :memberships
  has_many :tenant_portal_accesses, dependent: :destroy
  has_many :sent_tenant_portal_accesses, class_name: "TenantPortalAccess", foreign_key: :invited_by_user_id, dependent: :nullify

  attr_accessor :skip_default_entity_provisioning

  validates :email, presence: true, uniqueness: true
  validates :password_digest, presence: true
  # password is nil unless one is being set, so accounts with shorter
  # passwords from before this rule can still be updated.
  validates :password, length: { minimum: MIN_PASSWORD_LENGTH, message: "must be at least %{count} characters" }, allow_nil: true

  normalizes :email, with: ->(e) { e.strip.downcase }

  before_destroy :prevent_orphaning_entities, prepend: true
  after_create :provision_default_entity

  def default_entity
    memberships.includes(:entity).ordered_default.first&.entity
  end

  def landlord?
    memberships.exists?
  end

  def active_tenant_portal_accesses
    tenant_portal_accesses.active
  end

  def tenant_portal_access?
    active_tenant_portal_accesses.exists?
  end

  def accessible_tenant_tenancies
    Tenancy.joins(rentable_unit: :property, tenancy_parties: { party: :tenant_portal_accesses })
           .where(
             tenancy_parties: { role: "tenant" },
             tenant_portal_accesses: { user_id: id, revoked_at: nil }
           )
           .where.not(tenant_portal_accesses: { accepted_at: nil })
           .where("properties.entity_id = tenant_portal_accesses.entity_id")
           .distinct
  end

  private

    def provision_default_entity
      return if skip_default_entity_provisioning || memberships.exists?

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
