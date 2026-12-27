module Expenses
  class CreateForm < BaseForm
    validate :lines_match_page, if: :split?

    # Pass a property when the page belongs to one. Without it, the form's own
    # property_id says which.
    def initialize(entity:, property: nil, params: nil)
      super(entity: entity)
      @page_property = property
      assign_attributes(params) if params
    end

    # On a property's page, a line that names no property is about that one.
    def expense_lines_attributes=(submitted)
      super
      return unless (page = page_property)

      lines.each { |line| line.property_id ||= page.id }
    end

    # Returns the new expense, or nil with the reasons in `errors`.
    def save
      return unless valid?

      result = CreateService.call(
        entity: entity,
        property: (property unless split?),
        rentable_unit: (rentable_unit unless split?),
        payment_account_id: payment_account_id,
        expense_kind: expense_kind,
        amount: amount,
        paid_on: paid_on,
        vendor_name: vendor_name,
        external_reference: external_reference,
        description: description,
        lines: (lines.map(&:to_input) if split?)
      )

      if result.success?
        result.value!.data[:expense]
      else
        failure = result.failure
        add_failure(failure, record: failure.data && failure.data[:expense])
      end
    end

    private

      attr_reader :page_property

      def property
        page_property || super
      end

      def single_expense_is_valid
        if (page = page_property) && property_id && property_id != page.id
          errors.add(:property_id, "must match route property")
        else
          super
        end
      end

      def lines_match_page
        return unless (page = page_property)

        errors.add(:base, "Split lines must belong to #{page.address}") if lines.any? { |line| line.property_id != page.id }
      end

      # The service stops at the first problem with a split. The model names the
      # others, and a field it has already named keeps one message, not two.
      def add_failure(failure, record: nil)
        return super if !split? || (record && record.errors.any?)

        expense = unsaved_split
        expense.validate
        if payment_account_id && payment_account.nil?
          expense.errors.delete(:payment_account)
          errors.add(:payment_account_id, "Payment account was not found")
        end
        errors.merge!(expense.errors)
        super unless already_named?(failure)
      end

      def unsaved_split
        expense = unsaved_expense
        lines.each_with_index { |line, index| expense.expense_lines.build(line.to_input.merge(position: index)) }
        expense
      end

      # The model says amount_cents and payment_account where a form has amount
      # and payment_account_id.
      def already_named?(failure)
        field = failure.field
        return errors[:base].include?(failure.error) if field.nil?

        errors.attribute_names.any? do |name|
          name.to_s.delete_suffix("_cents").delete_suffix("_id") == field.to_s.delete_suffix("_id")
        end
      end
  end
end
