class DocumentAttachment < ApplicationRecord
  ATTACHABLE_TYPES = %w[Expense Tenancy Property].freeze

  CATEGORIES = %w[
    receipt
    invoice
    lease_agreement
    lease_addendum
    insurance_policy
    tax_bill
    form_1098
    other
  ].freeze

  CATEGORIES_BY_ATTACHABLE = {
    "Expense" => %w[receipt invoice other],
    "Tenancy" => %w[lease_agreement lease_addendum other],
    "Property" => %w[insurance_policy tax_bill form_1098 other]
  }.freeze

  CATEGORY_LABELS = {
    "receipt" => "Receipt",
    "invoice" => "Invoice",
    "lease_agreement" => "Lease agreement",
    "lease_addendum" => "Lease addendum",
    "insurance_policy" => "Insurance policy",
    "tax_bill" => "Property tax bill",
    "form_1098" => "Form 1098",
    "other" => "Other"
  }.freeze

  ALLOWED_CONTENT_TYPES = %w[
    application/pdf
    image/jpeg
    image/png
    image/webp
  ].freeze

  MAX_FILE_SIZE = 10.megabytes

  belongs_to :entity
  belongs_to :attachable, polymorphic: true

  has_one_attached :file

  normalizes :description, with: ->(v) { v.to_s.strip.presence }
  normalizes :filename, with: ->(v) { File.basename(v.to_s.strip) }

  validates :entity, presence: true
  validates :attachable, presence: true
  validates :attachable_type, inclusion: { in: ATTACHABLE_TYPES }
  validates :category, presence: true, inclusion: { in: CATEGORIES }
  validates :filename, presence: true
  validates :content_type, presence: true, inclusion: { in: ALLOWED_CONTENT_TYPES }
  validates :byte_size, presence: true, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_FILE_SIZE }
  validates :sha256, presence: true
  validates :tax_year, numericality: { only_integer: true, greater_than_or_equal_to: 1900, less_than_or_equal_to: 2200 }, allow_nil: true

  validate :file_must_be_attached
  validate :attachable_belongs_to_same_entity
  validate :category_allowed_for_attachable_type

  before_destroy :prevent_destroy_if_locked_by_period

  scope :recent_first, -> { order(created_at: :desc, id: :desc) }

  def self.categories_for(attachable)
    CATEGORIES_BY_ATTACHABLE.fetch(attachable.class.name, %w[other])
  end

  def category_label
    CATEGORY_LABELS.fetch(category, category.humanize)
  end

  def locked_by_accounting_period?
    return false unless entity

    case attachable
    when Expense
      entity.period_closed?(attachable.paid_on)
    when Property
      tax_year.present? && entity.tax_year_closed?(tax_year)
    else
      false
    end
  end

  private

    def file_must_be_attached
      return if file.attached? || attachment_changes["file"].present?

      errors.add(:file, "must be attached")
    end

    def attachable_belongs_to_same_entity
      return unless entity && attachable
      return unless ATTACHABLE_TYPES.include?(attachable_type)

      owner_entity = attachable.respond_to?(:accounting_entity) ? attachable.accounting_entity : attachable.entity
      return if owner_entity&.id == entity.id

      errors.add(:attachable, "must belong to the same entity")
    end

    def category_allowed_for_attachable_type
      return if attachable_type.blank? || category.blank?
      return unless ATTACHABLE_TYPES.include?(attachable_type) && CATEGORIES.include?(category)

      allowed = CATEGORIES_BY_ATTACHABLE.fetch(attachable_type, [])
      return if allowed.include?(category)

      errors.add(:category, "is not valid for #{attachable_type.downcase}")
    end

    def prevent_destroy_if_locked_by_period
      return unless locked_by_accounting_period?

      errors.add(:base, "Cannot delete attachment because its accounting period is closed (books closed through #{entity.books_closed_through}).")
      throw(:abort)
    end
end
