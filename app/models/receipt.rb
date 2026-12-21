class Receipt < ApplicationRecord
  include HasMoneyAttribute
  include LedgerPostable

  IMMUTABLE_POSTED_ATTRIBUTES = %w[
    entity_id
    tenancy_id
    payer_party_id
    payment_account_id
    amount_cents
    received_on
    payment_method
    external_reference
    memo
  ].freeze

  belongs_to :entity
  belongs_to :tenancy
  belongs_to :payer_party, class_name: "Party"
  belongs_to :payment_account, class_name: "Account"
  belongs_to :superseded_by, class_name: "Receipt", optional: true

  has_one :superseded_receipt, class_name: "Receipt", foreign_key: :superseded_by_id, dependent: :nullify
  has_one :imported_transaction, as: :confirmed_source
  has_many :journal_entries, as: :source, dependent: :restrict_with_error

  normalizes :payment_method, with: ->(m) { m&.strip&.downcase }
  normalizes :external_reference, with: ->(r) { r.presence&.strip }

  validates :entity, presence: true
  validates :tenancy, presence: true
  validates :payer_party, presence: true
  validates :received_on, presence: true
  validates :payment_method, presence: true
  validates :amount_cents, numericality: { only_integer: true, greater_than: 0 }
  # Bank references (OFX FITIDs, statement reference numbers) are only unique
  # within one financial account, so the same reference may appear once per
  # account.
  validates :external_reference, uniqueness: {
    scope: %i[entity_id payment_method payment_account_id],
    conditions: -> { where(voided_at: nil).where.not(external_reference: nil) },
    allow_nil: true
  }

  before_validation :assign_default_payment_account, on: :create

  validate :entity_matches_tenancy_owner
  validate :payer_party_matches_entity
  validate :payment_account_valid_for_receipt
  validate :superseded_by_same_entity, if: :superseded_by_id?
  validate :validate_amount_format

  ledger_postable immutable_attributes: IMMUTABLE_POSTED_ATTRIBUTES,
                  correctable: true,
                  service_namespace: "Receipts",
                  label: "receipt",
                  destroy_message: "Cannot delete a posted receipt"

  def tenancy=(t)
    super
    self.entity ||= t.accounting_entity if t && t.respond_to?(:accounting_entity)
  end

  money_attribute :amount

  def accounting_entity
    entity
  end

  private

    def entity_matches_tenancy_owner
      if tenancy.present? && entity.present? && tenancy.accounting_entity != entity
        errors.add(:tenancy, "must belong to the receipt entity")
      end
    end

    def payer_party_matches_entity
      if payer_party.present? && entity.present? && payer_party.entity != entity
        errors.add(:payer_party, "must belong to the receipt entity")
      end
    end

    def superseded_by_same_entity
      superseded = superseded_by
      if superseded && superseded.entity_id != entity_id
        errors.add(:superseded_by, "must belong to the same entity")
      end
    end

    def validate_amount_format
      if amount_cents.present? && amount_cents <= 0
        errors.add(:amount, "must be greater than 0")
      end
    end

    def assign_default_payment_account
      self.payment_account ||= entity&.default_operating_account
    end

    def payment_account_valid_for_receipt
      return unless payment_account

      if entity && payment_account.entity_id != entity_id
        errors.add(:payment_account, "must belong to the receipt entity")
      elsif !payment_account.cash_account?
        errors.add(:payment_account, "must be a cash or escrow bank account")
      elsif new_record? && !payment_account.active?
        errors.add(:payment_account, "must be active")
      end
    end
end
