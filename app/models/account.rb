class Account < ApplicationRecord
  belongs_to :entity
  has_many :postings, dependent: :restrict_with_error

  ACCOUNT_TYPES = %w[
    asset
    liability
    equity
    income
    expense
  ].freeze

  SUBTYPES = %w[
    system
    operating_cash
    escrow_cash
    credit_card
  ].freeze

  FINANCIAL_SUBTYPES = %w[
    operating_cash
    escrow_cash
    credit_card
  ].freeze

  CASH_SUBTYPES = %w[
    operating_cash
    escrow_cash
  ].freeze

  enum :account_type, ACCOUNT_TYPES.index_by(&:itself), prefix: false, validate: true
  enum :account_subtype, SUBTYPES.index_by(&:itself), prefix: false, validate: true

  scope :active, -> { where(active: true) }
  scope :financial, -> { where(account_subtype: FINANCIAL_SUBTYPES) }
  scope :cash_accounts, -> { where(account_subtype: CASH_SUBTYPES) }
  scope :escrow_accounts, -> { where(account_subtype: "escrow_cash") }
  scope :payment_sources_for_expenses, -> { active.where(account_subtype: FINANCIAL_SUBTYPES).or(active.where(key: "escrow_asset")).order(:account_type, :name, :id) }
  scope :payment_sources_for_transfers, -> { active.financial.order(:account_type, :name, :id) }
  scope :payment_sources_for_cash, -> { active.cash_accounts.order(:name, :id) }

  validates :key, presence: true,
                  uniqueness: { scope: :entity_id, case_sensitive: false },
                  format: { with: /\A[a-z0-9_]+\z/, message: "must contain only lowercase letters, numbers, and underscores" }
  validates :name, presence: true
  validates :account_type, presence: true
  validates :account_subtype, presence: true
  validates :last_four, format: { with: /\A\d{4}\z/, message: "must be 4 digits" }, allow_nil: true
  validate :subtype_matches_account_type
  validate :identity_fields_immutable, on: :update

  normalizes :key, with: ->(k) { k.strip.downcase }
  normalizes :name, with: ->(n) { n.strip }
  normalizes :institution_name, with: ->(v) { v.to_s.strip.presence }
  normalizes :last_four, with: ->(v) { v.to_s.strip.presence }

  def self.for_correction_select(base_scope, *included_accounts)
    accounts = base_scope.to_a # : Array[Account]
    included_accounts.compact.uniq(&:id).each do |account|
      accounts << account unless accounts.any? { |a| a.id == account.id }
    end
    accounts
  end

  def accounting_entity
    entity
  end

  def financial?
    FINANCIAL_SUBTYPES.include?(account_subtype)
  end

  def cash_account?
    CASH_SUBTYPES.include?(account_subtype)
  end

  def expense_payment_source?
    financial? || key == "escrow_asset"
  end

  def display_label
    last_four.present? ? "#{name} (••••#{last_four})" : name
  end

  def select_label
    active? ? display_label : "#{display_label} (Inactive)"
  end

  private

    def subtype_matches_account_type
      case account_subtype
      when "operating_cash", "escrow_cash"
        errors.add(:account_type, "must be asset for cash/escrow accounts") unless asset?
      when "credit_card"
        errors.add(:account_type, "must be liability for credit card accounts") unless liability?
      end
    end

    def identity_fields_immutable
      errors.add(:entity_id, "cannot be changed") if entity_id_changed?
      errors.add(:key, "cannot be changed") if key_changed?
      errors.add(:account_type, "cannot be changed") if account_type_changed?
      errors.add(:account_subtype, "cannot be changed") if account_subtype_changed?
    end
end
