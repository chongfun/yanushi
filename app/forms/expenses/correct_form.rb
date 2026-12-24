module Expenses
  class CorrectForm < BaseForm
    # Starts from the original expense, so a field the request leaves out keeps
    # its value.
    def initialize(expense:, params: nil)
      super(entity: expense.entity)
      @original = expense
      # Naming one property or category for the whole expense undoes its split.
      @stays_split = expense.split? && !(params && (params.key?(:property_id) || params.key?(:expense_kind)))
      @lines = expense.expense_lines.map { |line| LineForm.from(line) } if @stays_split
      assign_attributes(
        property_id: expense.property_id,
        rentable_unit_id: expense.rentable_unit_id,
        payment_account_id: expense.payment_account_id,
        expense_kind: expense.expense_kind,
        amount: expense.formatted_amount,
        paid_on: expense.paid_on,
        vendor_name: expense.vendor_name,
        external_reference: expense.external_reference,
        description: expense.description
      )
      return unless params

      assign_attributes(params)
      # With the page's switch on, a request without lines has none left.
      @lines = [] if split_mode == "1" && !params.key?(:expense_lines_attributes)
    end

    def split?
      super || (stays_split && split_mode != "0")
    end

    # Returns the replacement expense, or nil with the reasons in `errors`.
    def save
      return unless valid?

      result = CorrectService.call(
        expense: original,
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
        result.value!.data[:replacement]
      else
        failure = result.failure
        add_failure(failure, record: failure.data && failure.data[:expense])
      end
    end

    private

      attr_reader :original, :stays_split
  end
end
