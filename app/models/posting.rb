class Posting < ApplicationRecord
  belongs_to :entity
  belongs_to :journal_entry
  belongs_to :account
  belongs_to :property, optional: true
  belongs_to :rentable_unit, optional: true
  belongs_to :tenancy, optional: true
  belongs_to :party, optional: true

  validates :amount_cents, presence: true, numericality: { only_integer: true, other_than: 0 }
  before_validation :assign_entity_from_journal_entry, on: :create
  validate :entity_matches_journal_entry
  validate :account_belongs_to_journal_entry_entity
  validate :dimensions_belong_to_journal_entry_entity
  validate :dimension_hierarchy_coherent

  before_update :prevent_mutation
  before_destroy :prevent_mutation

  def debit?
    amount_cents.positive?
  end

  def credit?
    amount_cents.negative?
  end

  def debit_amount
    amount_cents.positive? ? amount_cents : nil
  end

  def credit_amount
    amount_cents.negative? ? -amount_cents : nil
  end

  def accounting_entity
    entity || journal_entry&.entity || account&.entity
  end

  private

    def assign_entity_from_journal_entry
      self.entity_id ||= journal_entry.entity_id if journal_entry
    end

    def entity_matches_journal_entry
      return unless entity_id && journal_entry&.entity_id

      if entity_id != journal_entry.entity_id
        errors.add(:entity, "must match the journal entry entity")
      end
    end

    def prevent_mutation
      errors.add(:base, "Posted journal postings are immutable")
      throw :abort
    end

    def account_belongs_to_journal_entry_entity
      return unless account && journal_entry&.entity_id

      if account.entity_id != journal_entry.entity_id
        errors.add(:account, "must belong to the journal entry entity")
      end
    end

    def dimensions_belong_to_journal_entry_entity
      return unless journal_entry

      entity_id = journal_entry.entity_id

      if (p = property) && p.entity_id != entity_id
        errors.add(:property, "must belong to the journal entry entity")
      end

      if (u = rentable_unit) && u.property.entity_id != entity_id
        errors.add(:rentable_unit, "must belong to the journal entry entity")
      end

      if (t = tenancy) && t.rentable_unit.property.entity_id != entity_id
        errors.add(:tenancy, "must belong to the journal entry entity")
      end

      if (prt = party) && prt.entity_id != entity_id
        errors.add(:party, "must belong to the journal entry entity")
      end
    end

    def dimension_hierarchy_coherent
      if (u = rentable_unit) && (p = property) && u.property_id != p.id
        errors.add(:property, "does not match rentable unit property")
      end

      if (t = tenancy)
        if (u = rentable_unit) && t.rentable_unit_id != u.id
          errors.add(:rentable_unit, "does not match tenancy rentable unit")
        end

        if (p = property) && t.rentable_unit.property_id != p.id
          errors.add(:property, "does not match tenancy property")
        end
      end
    end
end
