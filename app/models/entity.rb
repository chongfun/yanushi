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
  has_many :expenses, through: :properties
  has_many :charges, through: :tenancies
  has_many :receipts, dependent: :restrict_with_error
  has_many :parties, dependent: :destroy
  has_many :imported_transactions, dependent: :destroy
  has_many :source_documents, dependent: :destroy
  has_many :accounts, dependent: :restrict_with_error
  has_many :journal_entries, dependent: :restrict_with_error
  has_many :postings, dependent: :restrict_with_error

  validates :name, presence: true
  validates :entity_type, presence: true
  validates :timezone, presence: true
  validate :timezone_must_be_valid

  normalizes :name, with: ->(n) { n.to_s.strip }
  normalizes :timezone, with: ->(tz) { tz.to_s.strip.presence || "UTC" }

  after_create :provision_chart_of_accounts

  def accounting_entity
    self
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
