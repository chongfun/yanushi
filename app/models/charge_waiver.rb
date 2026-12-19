# Forgives part or all of a posted charge, such as a few cents a tenant came
# up short on a month's rent. It reduces what the tenant owes without any cash
# moving. Posting and voiding go through ChargeWaivers::CreateService and
# ChargeWaivers::VoidService.
class ChargeWaiver < ApplicationRecord
  belongs_to :charge

  has_many :journal_entries, as: :source, dependent: :restrict_with_error

  validates :amount_cents, numericality: { only_integer: true, greater_than: 0 }
  validates :occurred_on, presence: true
  validate :validate_occurred_on_window
  validate :prevent_direct_lifecycle_assignment
  validate :validate_immutability_when_posted, on: :update

  # Run this callback first so the user sees its error message instead of
  # the one from the journal_entries restriction.
  before_destroy :prevent_destroy_if_posted, prepend: true

  scope :posted, -> { where.not(posted_at: nil) }
  scope :active, -> { posted.where(voided_at: nil) }

  def posted?
    posted_at.present?
  end

  def voided?
    voided_at.present?
  end

  def active?
    posted? && !voided?
  end

  def tenancy
    charge&.tenancy
  end

  def accounting_entity
    tenancy&.accounting_entity
  end

  private

    def validate_occurred_on_window
      date = occurred_on
      return unless date

      errors.add(:occurred_on, "cannot be in the future") if date > Date.current

      charge_date = charge&.charge_date
      if charge_date && date < charge_date
        errors.add(:occurred_on, "cannot precede the charge being forgiven (#{charge_date})")
      end
    end

    def prevent_direct_lifecycle_assignment
      if new_record? ? posted_at.present? : will_save_change_to_posted_at?
        errors.add(:posted_at, "cannot be modified directly; posting is managed by ChargeWaivers::CreateService")
      end
      if new_record? ? voided_at.present? : will_save_change_to_voided_at?
        errors.add(:voided_at, "cannot be modified directly; use ChargeWaivers::VoidService")
      end
    end

    def validate_immutability_when_posted
      return unless posted_at_was.present?

      %w[charge_id amount_cents occurred_on memo].each do |field|
        if will_save_change_to_attribute?(field)
          errors.add(field.to_sym, "cannot be changed after forgiveness is posted")
        end
      end
    end

    def prevent_destroy_if_posted
      return unless posted? || journal_entries.exists?

      errors.add(:base, "Posted forgiveness cannot be deleted. Void it instead.")
      throw :abort
    end
end
