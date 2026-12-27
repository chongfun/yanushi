module Expenses
  # What the forms that record and correct an expense have in common.
  #
  # An expense has one property and category, or it is split into lines that each
  # name their own. The page can switch between the two, so a form holds both and
  # `split?` says which one counts.
  class BaseForm < ApplicationForm
    attribute :property_id, :integer
    attribute :rentable_unit_id, :integer
    attribute :payment_account_id, :integer
    attribute :expense_kind, :string
    # The services parse the amount and the date, so these two stay as typed.
    attribute :amount
    attribute :paid_on
    attribute :vendor_name, :string
    attribute :external_reference, :string
    attribute :description, :string
    # The page's own switch: "1" for a split, "0" for a single expense.
    attribute :split_mode, :string

    validate :single_expense_is_valid, unless: :split?

    # Shares the expense's param names, such as expense[amount], and its labels.
    def self.model_name
      Expense.model_name
    end

    def self.human_attribute_name(attribute, options = {})
      Expense.human_attribute_name(attribute, options)
    end

    def initialize(entity:)
      super()
      @entity = entity
    end

    # A request without the switch is a split when it has lines.
    def split?
      case split_mode
      when "1" then true
      when "0" then false
      else lines.any?
      end
    end

    def lines
      @lines ||= []
    end

    # Takes the lines as a list, or as the hash keyed by position that the page sends.
    def expense_lines_attributes=(submitted)
      entries = submitted.is_a?(Hash) ? submitted.values : submitted
      @lines = entries.grep(Hash).map { |entry| LineForm.new(entry) }.reject(&:removed?)
    end

    private

      attr_reader :entity

      # Both look only inside the entity, so another entity's id finds nothing.
      def property
        @property ||= entity.properties.find_by(id: property_id) if property_id
      end

      def rentable_unit
        @rentable_unit ||= property&.rentable_units&.find_by(id: rentable_unit_id) if rentable_unit_id
      end

      def payment_account
        @payment_account ||= entity.accounts.find_by(id: payment_account_id) if payment_account_id
      end

      # Asks the model about every field at once. The services stop at the first
      # one they can't use.
      def single_expense_is_valid
        if property.nil?
          errors.add(:property_id, "must belong to your properties")
        elsif rentable_unit_id && rentable_unit.nil?
          errors.add(:rentable_unit_id, "must belong to the selected property")
        else
          expense = unsaved_expense
          expense.assign_attributes(property: property, rentable_unit: rentable_unit, expense_kind: expense_kind)
          expense.validate
          if payment_account_id && payment_account.nil?
            expense.errors.delete(:payment_account)
            errors.add(:payment_account_id, "Payment account was not found")
          end
          errors.merge!(expense.errors)
        end
      end

      # The fields that a single expense and a split share, for the model to check.
      def unsaved_expense
        Expense.new(
          entity: entity,
          payment_account: payment_account,
          amount: amount,
          paid_on: DateParser.parse(paid_on),
          vendor_name: vendor_name,
          external_reference: external_reference,
          description: description
        )
      end
  end
end
