class Expense < ApplicationRecord
  EXPENSE_KINDS = %w[
    advertising
    auto_and_travel
    cleaning_and_maintenance
    commissions
    insurance
    legal_and_professional
    management
    mortgage_interest
    other_interest
    repairs
    supplies
    taxes
    utilities
    other
  ].freeze

  IMMUTABLE_POSTED_ATTRIBUTES = %w[
    entity_id
    property_id
    rentable_unit_id
    payment_account_id
    expense_kind
    amount_cents
    paid_on
    vendor_name
    external_reference
    description
  ].freeze

  belongs_to :entity
  belongs_to :property, optional: true
  belongs_to :rentable_unit, optional: true
  belongs_to :payment_account, class_name: "Account"
  belongs_to :superseded_by, class_name: "Expense", optional: true

  has_one :superseded_expense, class_name: "Expense", foreign_key: :superseded_by_id
  has_many :expense_lines, -> { order(:position, :id) }, dependent: :destroy, inverse_of: :expense
  has_many :journal_entries, as: :source, dependent: :restrict_with_error
  has_many :charges, foreign_key: :source_expense_id, dependent: :restrict_with_error
  has_many :reimbursement_charges, -> { where(charge_kind: "reimbursement") }, class_name: "Charge", foreign_key: :source_expense_id, dependent: :restrict_with_error
  has_many :document_attachments, as: :attachable, dependent: :destroy

  accepts_nested_attributes_for :expense_lines, allow_destroy: true

  enum :expense_kind, EXPENSE_KINDS.index_by(&:itself), prefix: false, validate: { allow_nil: true }

  validates :entity, presence: true
  validates :amount_cents, presence: true, numericality: { only_integer: true, greater_than: 0 }
  validates :paid_on, presence: true

  before_validation :sync_from_lines_and_defaults
  before_validation :assign_default_payment_account, on: :create

  validate :validate_property_belongs_to_entity
  validate :validate_rentable_unit_property_consistency
  validate :validate_lines_present_and_match_total
  validate :validate_payment_account_for_expense
  validate :validate_superseded_by_same_entity
  validate :prevent_mutation_after_posting, on: :update
  before_destroy :prevent_destroy_if_posted, prepend: true

  scope :active, -> { where(voided_at: nil) }
  scope :voided, -> { where.not(voided_at: nil) }
  scope :posted, -> { where.not(posted_at: nil) }

  attr_accessor :raw_amount, :force_split_mode

  def amount
    return nil if amount_cents.nil? || amount_cents.zero?

    BigDecimal(amount_cents.to_s) / 100
  end

  def amount=(val)
    @raw_amount = val.presence
    if val.present? && val.to_s.strip.present?
      begin
        self.amount_cents = (BigDecimal(val.to_s) * 100).round
      rescue StandardError
        self.amount_cents = nil
      end
    else
      self.amount_cents = nil
    end
  end

  def formatted_amount
    return @raw_amount if defined?(@raw_amount) && @raw_amount.present?
    return nil if amount.nil?

    sprintf("%.2f", amount)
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

  def superseded?
    superseded_by_id.present?
  end

  def lifecycle_status
    if superseded?
      :superseded
    elsif voided?
      :voided
    elsif posted?
      :posted
    else
      :draft
    end
  end

  def reimbursable_cents
    lines = expense_lines.reject(&:marked_for_destruction?)
    if lines.empty?
      return (expense_kind.nil? || EXPENSE_KINDS.include?(expense_kind)) ? amount_cents.to_i : 0
    end

    lines.select(&:deductible_expense?).sum { |line| line.amount_cents.to_i }
  end

  def total_active_reimbursement_cents
    reimbursement_charges.active.sum(:amount_cents)
  end

  def remaining_reimbursable_cents
    [ reimbursable_cents - total_active_reimbursement_cents, 0 ].max
  end

  def remaining_reimbursable_cents_for_tenancy(tenancy)
    return 0 unless tenancy

    remaining_reimbursable_cents_for_property(tenancy.property&.id, tenancy.rentable_unit_id)
  end

  def remaining_reimbursable_amount
    BigDecimal(remaining_reimbursable_cents.to_s) / 100
  end

  def reimbursed?
    reimbursement_charges.exists?
  end

  def fully_reimbursed?
    reimbursed? && remaining_reimbursable_cents <= 0
  end

  def accounting_entity
    entity || property&.entity
  end

  def split?
    lines = expense_lines.reject(&:marked_for_destruction?)
    lines.size > 1 || (lines.first.present? && !EXPENSE_KINDS.include?(lines.first.line_kind))
  end

  def property_ids
    lines = expense_lines.reject(&:marked_for_destruction?)
    if lines.any?
      lines.filter_map(&:property_id).uniq
    elsif (pid = property_id)
      [ pid ]
    else
      []
    end
  end

  def multi_property?
    property_ids.size > 1
  end

  def covers_property?(target_property_id)
    return false if target_property_id.blank?

    property_ids.include?(target_property_id.to_i)
  end

  def display_category
    if (kind = expense_kind.presence)
      return kind.titleize
    end

    lines = expense_lines.reject(&:marked_for_destruction?)
    if lines.any?
      "Split (#{lines.size} lines)"
    else
      "Expense"
    end
  end

  def property_label
    if (prop = property)
      prop.address
    else
      "Multiple properties (#{property_ids.size})"
    end
  end

  def reimbursable_cents_for_property(target_property_id, target_unit_id = nil)
    return 0 if target_property_id.blank?

    lines = expense_lines.reject(&:marked_for_destruction?)
    if lines.empty?
      return 0 unless property_id == target_property_id.to_i
      return 0 if target_unit_id.present? && rentable_unit_id.present? && rentable_unit_id != target_unit_id.to_i

      return amount_cents.to_i
    end

    lines.select do |line|
      line.property_id == target_property_id.to_i &&
        line.deductible_expense? &&
        (target_unit_id.blank? || line.rentable_unit_id.nil? || line.rentable_unit_id == target_unit_id.to_i)
    end.sum { |line| line.amount_cents.to_i }
  end

  def remaining_reimbursable_cents_for_property(target_property_id, target_unit_id = nil, excluding_charge_id: nil)
    return 0 if target_property_id.blank?

    prop_id = target_property_id.to_i
    shared_cap = 0
    unit_caps = Hash.new(0) # : Hash[Integer, Integer]

    lines = expense_lines.reject(&:marked_for_destruction?)
    if lines.empty?
      return 0 unless property_id == prop_id

      if (uid = rentable_unit_id)
        unit_caps[uid] = amount_cents.to_i
      else
        shared_cap = amount_cents.to_i
      end
    else
      lines.each do |line|
        next unless line.property_id == prop_id && line.deductible_expense?

        if (line_unit_id = line.rentable_unit_id)
          unit_caps[line_unit_id] = (unit_caps[line_unit_id] || 0) + line.amount_cents.to_i
        else
          shared_cap += line.amount_cents.to_i
        end
      end
    end

    active_reimbs = reimbursement_charges.active
    active_reimbs = active_reimbs.where.not(id: excluding_charge_id) if excluding_charge_id.present?
    reimbs_by_unit = active_reimbs
      .joins(tenancy: :rentable_unit)
      .where(rentable_units: { property_id: prop_id })
      .group("tenancies.rentable_unit_id")
      .sum(:amount_cents)

    if target_unit_id.present?
      uid = target_unit_id.to_i
      own_cap = unit_caps.fetch(uid, 0).to_i
      own_reimb = reimbs_by_unit[uid].to_i
      other_shared_used = reimbs_by_unit.sum do |other_uid, cents|
        other_uid == uid ? 0 : [ cents.to_i - unit_caps.fetch(other_uid, 0).to_i, 0 ].max
      end.to_i
      available_shared = [ shared_cap - other_shared_used, 0 ].max.to_i
      [ own_cap + available_shared - own_reimb, 0 ].max.to_i
    else
      [ shared_cap + unit_caps.values.sum.to_i - reimbs_by_unit.values.sum.to_i, 0 ].max.to_i
    end
  end

  def eligible_tenancies
    base = Tenancy.joins(:rentable_unit)
                  .includes({ rentable_unit: :property }, { tenancy_parties: :party })
                  .order(:id)

    lines = expense_lines.reject(&:marked_for_destruction?)
    if lines.any?
      deductible_lines = lines.select(&:deductible_expense?)
      unit_ids = deductible_lines.select { |l| l.rentable_unit_id.present? }.map(&:rentable_unit_id).compact.uniq
      whole_prop_ids = deductible_lines.select { |l| l.rentable_unit_id.nil? }.map(&:property_id).compact.uniq
      if whole_prop_ids.any? && unit_ids.any?
        base.where(
          "rentable_units.property_id IN (:props) OR rentable_units.id IN (:units)",
          props: whole_prop_ids,
          units: unit_ids
        )
      elsif whole_prop_ids.any?
        base.where(rentable_units: { property_id: whole_prop_ids })
      elsif unit_ids.any?
        base.where(rentable_unit_id: unit_ids)
      else
        Tenancy.none
      end
    elsif (unit = rentable_unit)
      base.where(rentable_unit_id: unit.id)
    elsif (prop = property)
      base.where(rentable_units: { property_id: prop.id })
    else
      Tenancy.none
    end
  end

  private

    def sync_from_lines_and_defaults
      return if posted_at_was.present?

      active_lines = expense_lines.reject(&:marked_for_destruction?)
      self.entity ||= property&.entity || active_lines.first&.property&.entity

      if new_record? && active_lines.empty? && property.present? && expense_kind.present? &&
         EXPENSE_KINDS.include?(expense_kind) && amount_cents.to_i.positive?
        expense_lines.build(
          property: property,
          rentable_unit: rentable_unit,
          line_kind: expense_kind,
          amount_cents: amount_cents,
          memo: description,
          position: 0
        )
        return
      end

      return if active_lines.empty?

      unique_props = active_lines.map(&:property_id).compact.uniq
      if unique_props.size == 1
        self.property_id = unique_props.first
        unique_units = active_lines.map(&:rentable_unit_id).uniq
        self.rentable_unit_id = unique_units.size == 1 ? unique_units.first : nil
      else
        self.property_id = nil
        self.rentable_unit_id = nil
      end

      unique_kinds = active_lines.map(&:line_kind).compact.uniq
      self.expense_kind = if unique_kinds.size == 1 && EXPENSE_KINDS.include?(unique_kinds.first)
        unique_kinds.first
      else
        nil
      end
    end

    def validate_property_belongs_to_entity
      return unless (prop = property) && (owner = accounting_entity)

      if prop.entity_id != owner.id
        errors.add(:property, "must belong to the expense entity")
      end
    end

    def validate_lines_present_and_match_total
      active_lines = expense_lines.reject(&:marked_for_destruction?)
      if active_lines.empty?
        errors.add(:property, "can't be blank") if property.nil?
        errors.add(:expense_kind, "can't be blank") if expense_kind.nil?
      elsif amount_cents.to_i.positive?
        line_sum = active_lines.sum { |l| l.amount_cents.to_i }
        if line_sum != amount_cents.to_i
          errors.add(:base, "Split lines total must equal the expense amount")
        end
      end
    end

    def validate_rentable_unit_property_consistency
      return unless property_id.present?
      return unless (unit = rentable_unit)

      if unit.property_id != property_id
        errors.add(:rentable_unit, "must belong to the selected property")
      end
    end

    def validate_superseded_by_same_entity
      return unless (superseded = superseded_by)

      if superseded.accounting_entity != accounting_entity
        errors.add(:superseded_by, "must belong to the same entity")
      end
    end

    def prevent_mutation_after_posting
      if will_save_change_to_attribute?(:voided_at)
        errors.add(:voided_at, "cannot be modified directly; use Expenses::VoidService")
      end

      return unless posted_at_was.present?

      if will_save_change_to_attribute?(:posted_at)
        errors.add(:posted_at, "cannot be modified once posted")
      end

      if will_save_change_to_attribute?(:superseded_by_id)
        errors.add(:superseded_by_id, "cannot be modified directly")
      end

      IMMUTABLE_POSTED_ATTRIBUTES.each do |attr|
        if will_save_change_to_attribute?(attr)
          errors.add(attr.to_sym, "cannot be modified after expense is posted")
        end
      end
    end

    def prevent_destroy_if_posted
      if posted? || journal_entries.exists?
        errors.add(:base, "Cannot delete a posted expense. Void the expense instead.")
        throw(:abort)
      end
    end

    def assign_default_payment_account
      self.payment_account ||= accounting_entity&.default_operating_account
    end

    def validate_payment_account_for_expense
      return unless payment_account

      entity = accounting_entity
      if entity && payment_account.entity_id != entity.id
        errors.add(:payment_account, "must belong to the expense entity")
      elsif !payment_account.expense_payment_source?
        errors.add(:payment_account, "must be an operating cash, escrow, or credit card account")
      elsif new_record? && !payment_account.active?
        errors.add(:payment_account, "must be active")
      end
    end
end
