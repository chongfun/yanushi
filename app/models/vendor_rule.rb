class VendorRule < ApplicationRecord
  belongs_to :entity
  belongs_to :property, optional: true
  belongs_to :rentable_unit, optional: true

  normalizes :match_pattern, with: ->(v) { v.to_s.strip.downcase.squish }
  normalizes :vendor_name, with: ->(v) { v.to_s.strip.presence }

  validates :entity, presence: true
  validates :match_pattern, presence: true, uniqueness: { scope: :entity_id, case_sensitive: false }
  validates :expense_kind, presence: true, inclusion: { in: Expense::EXPENSE_KINDS }

  validate :property_belongs_to_entity
  validate :rentable_unit_belongs_to_property_and_entity

  scope :ordered_for_matching, -> { order(Arel.sql("LENGTH(match_pattern) DESC, id ASC")) }

  def matches?(text)
    haystack = text.to_s.downcase.squish
    return false if haystack.empty? || match_pattern.blank?

    haystack.include?(match_pattern)
  end

  def accounting_entity
    entity
  end

  private

    def property_belongs_to_entity
      prop = property
      return unless prop && entity
      return if prop.entity_id == entity_id

      errors.add(:property, "must belong to the same entity")
    end

    def rentable_unit_belongs_to_property_and_entity
      unit = rentable_unit
      return unless unit

      prop = property
      if entity && unit.property&.entity_id != entity_id
        errors.add(:rentable_unit, "must belong to the same entity")
      elsif prop && unit.property_id != prop.id
        errors.add(:rentable_unit, "must belong to the selected property")
      end
    end
end
