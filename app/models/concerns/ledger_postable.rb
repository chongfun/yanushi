module LedgerPostable
  def self.included(base)
    target = base # : untyped
    target.extend(ClassMethods)
    empty_cfg = {} # : Hash[Symbol, untyped]
    target.class_attribute(:ledger_postable_config, instance_writer: false, default: empty_cfg)

    target.validate(:prevent_direct_lifecycle_assignment)
    target.validate(:prevent_mutation_after_posting, on: :update)
    target.before_destroy(:prevent_destroy_if_posted, prepend: true)

    target.scope(:posted, -> {
      rel = self # : untyped
      rel.where.not(posted_at: nil)
    })
    target.scope(:voided, -> {
      rel = self # : untyped
      rel.where.not(voided_at: nil)
    })
    target.scope(:active, -> {
      rel = self # : untyped
      rel.where.not(posted_at: nil).where(voided_at: nil)
    })
  end

  module ClassMethods
    def ledger_postable(immutable_attributes:, service_namespace:, correctable: false, label: nil, destroy_message: nil)
      klass = self # : untyped
      resolved_label = label || klass.model_name.human.downcase
      klass.ledger_postable_config = {
        immutable_attributes: immutable_attributes.map(&:to_s).freeze,
        correctable: correctable,
        service_namespace: service_namespace,
        label: resolved_label,
        destroy_message: destroy_message || "Cannot delete a posted #{resolved_label}. Void it instead."
      }.freeze

      if correctable
        klass.scope(:superseded, -> {
          rel = self # : untyped
          rel.where.not(superseded_by_id: nil)
        })
      end
    end
  end

  def posted?
    read_attribute(:posted_at).present?
  end

  def voided?
    read_attribute(:voided_at).present?
  end

  def active?
    posted? && !voided?
  end

  def superseded?
    return false unless lifecycle_cfg[:correctable]

    read_attribute(:superseded_by_id).present?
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

  def mark_posted!(at = Time.current)
    update_columns(posted_at: at)
    self
  end

  def mark_voided!(at = Time.current)
    update_columns(voided_at: at)
    self
  end

  def mark_superseded!(replacement, at = Time.current)
    raise ArgumentError, "#{self.class.name} does not support supersession" unless lifecycle_cfg[:correctable]

    rep_id = replacement.is_a?(ActiveRecord::Base) ? replacement.id : replacement
    update_columns(voided_at: at, superseded_by_id: rep_id)
    self
  end

  private

    def lifecycle_cfg
      klass = self.class # : untyped
      klass.ledger_postable_config # : Hash[Symbol, untyped]
    end

    def prevent_direct_lifecycle_assignment
      cfg = lifecycle_cfg

      ns = cfg[:service_namespace]
      if new_record? ? posted? : will_save_change_to_attribute?(:posted_at)
        errors.add(:posted_at, "cannot be modified directly; posting is managed by #{ns}::CreateService")
      end

      if new_record? ? voided? : will_save_change_to_attribute?(:voided_at)
        void_hint = cfg[:correctable] ? "#{ns}::VoidService or #{ns}::CorrectService" : "#{ns}::VoidService"
        errors.add(:voided_at, "cannot be modified directly; use #{void_hint}")
      end

      if cfg[:correctable] && (new_record? ? read_attribute(:superseded_by_id).present? : will_save_change_to_attribute?(:superseded_by_id))
        errors.add(:superseded_by_id, "cannot be modified directly; use #{ns}::CorrectService")
      end
    end

    def prevent_mutation_after_posting
      return unless attribute_was("posted_at").present?

      cfg = lifecycle_cfg
      label = cfg[:label]
      attrs = cfg[:immutable_attributes] # : Array[String]
      attrs.each do |attr|
        if will_save_change_to_attribute?(attr)
          errors.add(attr.to_sym, "cannot be modified after #{label} is posted")
        end
      end
    end

    def prevent_destroy_if_posted
      entries = public_send(:journal_entries) # : untyped
      return unless posted? || entries.exists?

      cfg = lifecycle_cfg
      errors.add(:base, cfg[:destroy_message] || "Cannot delete a posted record. Void it instead.")
      throw(:abort)
    end
end
