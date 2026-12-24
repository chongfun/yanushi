class OpeningBalance < ApplicationRecord
  DIRECTIONS = %w[debit credit].freeze

  belongs_to :entity
  belongs_to :account
  belongs_to :property, optional: true
  belongs_to :rentable_unit, optional: true
  belongs_to :tenancy, optional: true
  belongs_to :party, optional: true
  has_many :journal_entries, as: :source, dependent: :restrict_with_error

  enum :direction, DIRECTIONS.index_by(&:itself), validate: true

  normalizes :memo, with: ->(v) { v.to_s.strip.presence }

  validates :entity, presence: true
  validates :account, presence: true
  validates :direction, presence: true
  validates :amount_cents, presence: true, numericality: { only_integer: true, greater_than: 0, allow_nil: true }
  validates :occurred_on, presence: true

  validate :account_belongs_to_entity_and_not_offset
  validate :optional_dimensions_belong_to_entity

  scope :active, -> { where(voided_at: nil) }
  scope :posted, -> { where.not(posted_at: nil) }
  scope :voided, -> { where.not(voided_at: nil) }

  def posted?
    posted_at.present?
  end

  def voided?
    voided_at.present?
  end

  def active?
    !voided?
  end

  def accounting_entity
    entity
  end

  private

    def account_belongs_to_entity_and_not_offset
      acct = account
      return unless acct

      if entity && acct.entity_id != entity_id
        errors.add(:account, "must belong to the same entity")
      elsif acct.key == "opening_balance_equity"
        errors.add(:account, "cannot target Opening Balance Equity directly")
      end
    end

    def optional_dimensions_belong_to_entity
      return unless entity

      prop = property
      unit = rentable_unit
      ten = tenancy
      par = party

      errors.add(:property, "must belong to the same entity") if prop && prop.entity_id != entity_id

      if unit && unit.property.entity_id != entity_id
        errors.add(:rentable_unit, "must belong to the same entity")
      elsif prop && unit && unit.property_id != prop.id
        errors.add(:rentable_unit, "must belong to the selected property")
      end

      errors.add(:tenancy, "must belong to the same entity") if ten && ten.accounting_entity&.id != entity_id
      errors.add(:party, "must belong to the same entity") if par && par.entity_id != entity_id
    end
end
