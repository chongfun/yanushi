class Membership < ApplicationRecord
  ROLES = %w[
    owner
    manager
    accountant_read_only
  ].freeze

  enum :role, ROLES.index_by(&:itself), prefix: false, validate: true

  belongs_to :user
  belongs_to :entity

  validates :role, presence: true
  validates :user_id, uniqueness: { scope: :entity_id }

  def can_write?
    owner? || manager?
  end

  def read_only?
    accountant_read_only?
  end

  def can_manage_entity?
    owner?
  end
end
