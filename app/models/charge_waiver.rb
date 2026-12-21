# Forgives part or all of a posted charge, such as a few cents a tenant came
# up short on a month's rent. It reduces what the tenant owes without any cash
# moving. Posting and voiding go through ChargeWaivers::CreateService and
# ChargeWaivers::VoidService.
class ChargeWaiver < ApplicationRecord
  include LedgerPostable

  IMMUTABLE_POSTED_ATTRIBUTES = %w[charge_id amount_cents occurred_on memo].freeze

  belongs_to :charge

  has_many :journal_entries, as: :source, dependent: :restrict_with_error

  validates :amount_cents, numericality: { only_integer: true, greater_than: 0 }
  validates :occurred_on, presence: true
  validate :validate_occurred_on_window

  ledger_postable immutable_attributes: IMMUTABLE_POSTED_ATTRIBUTES,
                  correctable: false,
                  service_namespace: "ChargeWaivers",
                  label: "forgiveness",
                  destroy_message: "Posted forgiveness cannot be deleted. Void it instead."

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
end
