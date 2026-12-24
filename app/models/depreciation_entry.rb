class DepreciationEntry < ApplicationRecord
  IMMUTABLE_POSTED_ATTRIBUTES = %w[
    entity_id
    capital_asset_id
    tax_year
    amount_cents
    occurred_on
    memo
  ].freeze

  belongs_to :entity
  belongs_to :capital_asset, inverse_of: :depreciation_entries
  belongs_to :superseded_by, class_name: "DepreciationEntry", optional: true

  has_one :superseded_entry, class_name: "DepreciationEntry", foreign_key: :superseded_by_id, dependent: :nullify
  has_many :journal_entries, as: :source, dependent: :restrict_with_error

  normalizes :memo, with: ->(m) { m.to_s.strip.presence }

  validates :tax_year, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 1900, less_than_or_equal_to: 2200, allow_nil: true }
  validates :amount_cents, presence: true, numericality: { only_integer: true, greater_than: 0, allow_nil: true }
  validates :occurred_on, presence: true
  validates :tax_year, uniqueness: {
    scope: :capital_asset_id,
    conditions: -> { where(voided_at: nil) },
    message: "already has an active depreciation entry for this asset"
  }, if: :active?

  before_validation :assign_entity_from_asset

  validate :validate_year_alignment
  validate :validate_capital_asset_eligibility
  validate :validate_within_remaining_basis
  validate :prevent_mutation_after_posting, on: :update
  before_destroy :prevent_destroy_if_posted, prepend: true

  scope :active, -> { where(voided_at: nil) }
  scope :voided, -> { where.not(voided_at: nil) }
  scope :posted, -> { where.not(posted_at: nil) }

  def accounting_entity
    entity || capital_asset&.accounting_entity
  end

  def posted?
    posted_at.present?
  end

  def voided?
    voided_at.present?
  end

  def active?
    voided_at.nil?
  end

  private

    def assign_entity_from_asset
      self.entity ||= capital_asset&.entity
    end

    def validate_year_alignment
      return unless tax_year.present? && occurred_on.present?

      if occurred_on.year != tax_year.to_i
        errors.add(:occurred_on, "year must match tax year #{tax_year}")
      end
    end

    def validate_capital_asset_eligibility
      asset = capital_asset
      return unless asset

      if entity_id.present? && asset.entity_id != entity_id
        errors.add(:capital_asset, "must belong to the same entity")
      end

      if new_record? && asset.voided?
        errors.add(:capital_asset, "must be active to record depreciation")
      end

      if asset.placed_in_service_on && tax_year.present? && asset.placed_in_service_on.year > tax_year.to_i
        errors.add(:tax_year, "cannot precede asset placed-in-service year (#{asset.placed_in_service_on.year})")
      end

      if (disp = asset.disposed_on) && tax_year.present? && disp.year < tax_year.to_i
        errors.add(:tax_year, "cannot be after asset disposal year (#{disp.year})")
      end
    end

    def validate_within_remaining_basis
      asset = capital_asset
      return unless asset && active? && amount_cents.to_i.positive?

      prior_total = asset.depreciation_entries.active.where.not(id: id).sum(:amount_cents).to_i
      available = asset.depreciable_basis_cents.to_i - prior_total
      if amount_cents.to_i > available
        errors.add(:amount_cents, "exceeds remaining depreciable basis ($#{format('%.2f', [ available, 0 ].max / 100.0)})")
      end
    end

    def prevent_mutation_after_posting
      return unless posted_at_was.present?

      if will_save_change_to_attribute?(:voided_at)
        errors.add(:voided_at, "cannot be modified directly; use DepreciationEntries::VoidService")
      end
      if will_save_change_to_attribute?(:posted_at)
        errors.add(:posted_at, "cannot be modified once posted")
      end

      IMMUTABLE_POSTED_ATTRIBUTES.each do |attr|
        if will_save_change_to_attribute?(attr)
          errors.add(attr.to_sym, "cannot be modified after depreciation entry is posted")
        end
      end
    end

    def prevent_destroy_if_posted
      if posted? || journal_entries.exists?
        errors.add(:base, "Cannot delete a posted depreciation entry. Void it instead.")
        throw(:abort)
      end
    end
end
