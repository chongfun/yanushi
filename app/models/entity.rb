class Entity < ApplicationRecord
  ENTITY_TYPES = %w[
    individual
    llc
    partnership
    trust
    corporation
    other
  ].freeze

  enum :entity_type, ENTITY_TYPES.index_by(&:itself), prefix: false, validate: true

  has_many :memberships, dependent: :destroy
  has_many :users, through: :memberships
  has_many :sessions, foreign_key: :current_entity_id, dependent: :nullify

  has_many :properties, dependent: :destroy
  has_many :rentable_units, through: :properties
  has_many :tenancies, through: :rentable_units
  has_many :expenses, dependent: :restrict_with_error
  has_many :charges, through: :tenancies
  has_many :receipts, dependent: :restrict_with_error
  has_many :parties, dependent: :destroy
  has_many :tenant_portal_accesses, dependent: :destroy
  has_many :imported_transactions, dependent: :destroy
  has_many :source_documents, dependent: :destroy
  has_many :vendor_rules, dependent: :destroy
  has_many :document_attachments, dependent: :destroy
  has_many :accounts, dependent: :restrict_with_error
  has_many :journal_entries, dependent: :restrict_with_error
  has_many :postings, dependent: :restrict_with_error
  has_many :transfers, dependent: :restrict_with_error
  has_many :capital_assets, dependent: :restrict_with_error
  has_many :depreciation_entries, dependent: :restrict_with_error
  has_many :opening_balances, dependent: :restrict_with_error
  has_many :accounting_period_events, dependent: :destroy

  validates :name, presence: true
  validates :entity_type, presence: true
  validates :timezone, presence: true
  validate :timezone_must_be_valid

  normalizes :name, with: ->(n) { n.to_s.strip }
  normalizes :timezone, with: ->(tz) { tz.to_s.strip.presence || "UTC" }
  normalizes :tenant_facing_name, :mailing_address, :phone_number, :email_address,
             with: ->(value) { value.to_s.strip.presence }

  after_create :provision_chart_of_accounts

  def accounting_entity
    self
  end

  # Returns the name a tenant sees for their landlord, in the portal and on
  # documents. The entity name stands in until the landlord sets one.
  def landlord_name
    tenant_facing_name.presence || name
  end

  # Lists how a tenant can reach the landlord, for a document's letterhead.
  def landlord_contact_lines
    [ mailing_address, phone_number, email_address ].filter_map(&:presence)
  end

  def default_operating_account
    accounts.active.find_by(key: "cash") ||
      accounts.active.where(account_subtype: "operating_cash").order(:id).first ||
      accounts.cash_accounts.active.order(:id).first
  end

  def default_escrow_account
    accounts.escrow_accounts.active.order(:id).first || default_operating_account
  end

  def period_closed?(date)
    closed_date = books_closed_through
    return false unless closed_date && date

    target_date = date.is_a?(Date) ? date : date.to_date
    target_date <= closed_date
  end

  def tax_year_closed?(year)
    return false unless year

    period_closed?(Date.new(year.to_i, 12, 31))
  end

  def increment_inbox_revision!
    increment!(:inbox_revision)
  end

  private

    def provision_chart_of_accounts
      Accounting::ChartOfAccounts.ensure_for(self)
    end

    def timezone_must_be_valid
      return if timezone.blank?
      return if ActiveSupport::TimeZone[timezone].present?

      errors.add(:timezone, "is not a recognized time zone")
    end
end
