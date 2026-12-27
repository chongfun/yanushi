module Expenses
  class PostService
    def self.call(...)
      new(...).call
    end

    def initialize(expense:)
      @expense = expense
    end

    def call
      return ServiceResult.failure(error: "Expense is required", code: :invalid_input) unless expense
      return ServiceResult.failure(error: "Expense must have an owner", code: :invalid_input) unless expense.accounting_entity

      lines = expense.expense_lines.includes(:property, :rentable_unit).to_a

      if lines.empty?
        account_key = Expenses::AccountMap.account_key_for(expense.expense_kind || "")
        postings = [
          Accounting::PostingSpec.new(
            account_key: account_key,
            amount_cents: expense.amount_cents,
            property: expense.property,
            rentable_unit: expense.rentable_unit
          ),
          Accounting::PostingSpec.new(
            account: expense.payment_account,
            amount_cents: -expense.amount_cents,
            property: expense.property,
            rentable_unit: expense.rentable_unit
          )
        ]
      else
        debit_postings = lines.map do |line|
          account_key = Expenses::AccountMap.account_key_for(line.line_kind)
          Accounting::PostingSpec.new(
            account_key: account_key,
            amount_cents: line.amount_cents,
            property: line.property,
            rentable_unit: line.rentable_unit,
            memo: line.memo
          )
        end

        credit_postings = lines.group_by(&:property).map do |prop, prop_lines|
          unique_units = prop_lines.map(&:rentable_unit).compact.uniq
          credit_unit = (unique_units.size == 1 && prop_lines.all? { |l| l.rentable_unit_id == unique_units.first.id }) ? unique_units.first : nil

          Accounting::PostingSpec.new(
            account: expense.payment_account,
            amount_cents: -prop_lines.sum { |l| l.amount_cents.to_i },
            property: prop,
            rentable_unit: credit_unit
          )
        end

        postings = debit_postings + credit_postings
      end

      description = if (kind = expense.expense_kind.presence)
        "#{AccountMap.line_kind_label(kind)} expense"
      else
        expense.description.presence || "Split expense"
      end

      Accounting::PostEntryService.call(
        entity: expense.accounting_entity,
        source: expense,
        event_type: "expense_posted",
        occurred_on: expense.paid_on,
        description: description,
        postings: postings
      )
    rescue Expenses::AccountMap::UnknownExpenseKindError => e
      ServiceResult.failure(error: e.message, code: :invalid_expense_kind)
    end

    private

      attr_reader :expense
  end
end
