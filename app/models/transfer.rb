class Transfer < ApplicationRecord
  belongs_to :entity
  belongs_to :from_account, class_name: "Account"
  belongs_to :to_account, class_name: "Account"
  belongs_to :superseded_by, class_name: "Transfer", optional: true

  has_one :superseded_transfer, class_name: "Transfer", foreign_key: :superseded_by_id, dependent: :nullify
  has_many :journal_entries, as: :source, dependent: :restrict_with_error

  normalizes :memo, with: ->(m) { m.to_s.strip.presence }
  normalizes :external_reference, with: ->(r) { r.to_s.strip.presence }

  validates :amount_cents, presence: true, numericality: { only_integer: true, greater_than: 0 }
  validates :occurred_on, presence: true
  validate :validate_distinct_accounts
  validate :validate_accounts_belong_to_entity
  validate :validate_accounts_are_financial
  validate :validate_accounts_active_on_create, on: :create
  validate :validate_superseded_by_same_entity, if: :superseded_by_id?
  validate :prevent_mutation_after_posting, on: :update

  before_destroy :prevent_destroy_if_posted

  scope :active, -> { where(voided_at: nil) }
  scope :voided, -> { where.not(voided_at: nil) }
  scope :posted, -> { where.not(posted_at: nil) }

  attr_accessor :raw_amount

  def amount
    return nil if amount_cents.nil? || amount_cents.zero?

    BigDecimal(amount_cents.to_s) / 100
  end

  def amount=(value)
    @raw_amount = value.presence
    if value.blank?
      write_attribute(:amount_cents, nil)
      return
    end

    str = value.is_a?(Numeric) ? value.to_s : value.to_s.strip
    if str.match?(/\A\d+(\.\d{1,2})?\z/)
      self.amount_cents = (BigDecimal(str) * 100).round
    else
      write_attribute(:amount_cents, nil)
    end
  end

  def posted?
    posted_at.present?
  end

  def voided?
    voided_at.present?
  end

  def superseded?
    superseded_by_id.present?
  end

  def active?
    !voided?
  end

  def accounting_entity
    entity
  end

  private

    def validate_distinct_accounts
      return unless from_account_id && to_account_id

      if from_account_id == to_account_id
        errors.add(:to_account, "must differ from the source account")
      end
    end

    def validate_accounts_belong_to_entity
      return unless entity_id

      if from_account && from_account.entity_id != entity_id
        errors.add(:from_account, "must belong to the same entity")
      end

      if to_account && to_account.entity_id != entity_id
        errors.add(:to_account, "must belong to the same entity")
      end
    end

    def validate_accounts_are_financial
      if from_account && !from_account.financial?
        errors.add(:from_account, "must be a financial account (checking, escrow, or credit card)")
      end

      if to_account && !to_account.financial?
        errors.add(:to_account, "must be a financial account (checking, escrow, or credit card)")
      end
    end

    def validate_accounts_active_on_create
      if from_account && !from_account.active?
        errors.add(:from_account, "must be active")
      end

      if to_account && !to_account.active?
        errors.add(:to_account, "must be active")
      end
    end

    def validate_superseded_by_same_entity
      superseded = superseded_by
      if superseded && superseded.entity_id != entity_id
        errors.add(:superseded_by, "must belong to the same entity")
      end
    end

    def prevent_mutation_after_posting
      return unless posted_at_was.present?

      if will_save_change_to_voided_at?
        errors.add(:voided_at, "cannot be modified directly; use Transfers::VoidService or Transfers::CorrectService")
      end
      if will_save_change_to_posted_at?
        errors.add(:posted_at, "cannot be modified directly once posted")
      end
      if will_save_change_to_superseded_by_id?
        errors.add(:superseded_by_id, "cannot be modified directly; use Transfers::CorrectService")
      end

      protected_attrs = %w[entity_id from_account_id to_account_id amount_cents occurred_on memo external_reference]
      if protected_attrs.any? { |attr| will_save_change_to_attribute?(attr) }
        errors.add(:base, "Posted transfers are immutable records")
      end
    end

    def prevent_destroy_if_posted
      if posted? || journal_entries.exists?
        errors.add(:base, "Cannot delete a posted transfer. Void it instead.")
        throw :abort
      end
    end
end
