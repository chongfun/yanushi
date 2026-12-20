class ExpenseLine < ApplicationRecord
  LINE_KINDS = Expenses::AccountMap::LINE_KINDS

  belongs_to :expense, inverse_of: :expense_lines
  belongs_to :property
  belongs_to :rentable_unit, optional: true

  normalizes :memo, with: ->(m) { m.to_s.strip.presence }

  validates :line_kind, presence: true, inclusion: { in: LINE_KINDS }
  validates :amount_cents, presence: true, numericality: { only_integer: true, greater_than: 0 }
  validates :position, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  validate :validate_unit_belongs_to_property
  validate :validate_property_belongs_to_expense_entity
  validate :prevent_mutation_after_parent_posted
  before_destroy :prevent_destroy_if_parent_posted

  attr_accessor :raw_amount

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

  def label
    Expenses::AccountMap.line_kind_label(line_kind)
  end

  def deductible_expense?
    Expense::EXPENSE_KINDS.include?(line_kind)
  end

  private

    def validate_unit_belongs_to_property
      return unless property_id.present?
      return unless (unit = rentable_unit)

      if unit.property_id != property_id
        errors.add(:rentable_unit, "must belong to the selected property")
      end
    end

    def validate_property_belongs_to_expense_entity
      return unless (parent_expense = expense) && (prop = property)

      target_entity = parent_expense.accounting_entity
      if target_entity && prop.entity_id != target_entity.id
        errors.add(:property, "must belong to the same entity")
      end
    end

    def prevent_mutation_after_parent_posted
      return unless parent_expense_posted?

      errors.add(:base, "Expense lines cannot be modified after the expense is posted")
    end

    def prevent_destroy_if_parent_posted
      if parent_expense_posted?
        errors.add(:base, "Expense lines cannot be deleted after the expense is posted")
        throw(:abort)
      end
    end

    def parent_expense_posted?
      parent = expense
      return true if parent&.persisted? && parent.posted?

      if persisted? && will_save_change_to_expense_id?
        original_id = expense_id_in_database
        return true if original_id.present? && Expense.where(id: original_id).where.not(posted_at: nil).exists?
      end

      false
    end
end
