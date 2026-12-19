module Expenses
  class AccountMap
    UnknownExpenseKindError = Class.new(StandardError)

    MAPPING = {
      "advertising" => "expense_advertising",
      "auto_and_travel" => "expense_auto_travel",
      "cleaning_and_maintenance" => "expense_cleaning_maintenance",
      "commissions" => "expense_commissions",
      "insurance" => "expense_insurance",
      "legal_and_professional" => "expense_legal_professional",
      "management" => "expense_management",
      "mortgage_interest" => "expense_mortgage_interest",
      "other_interest" => "expense_other_interest",
      "repairs" => "expense_repairs",
      "supplies" => "expense_supplies",
      "taxes" => "expense_taxes",
      "utilities" => "expense_utilities",
      "other" => "expense_other"
    }.freeze

    NON_EXPENSE_LINE_MAPPINGS = {
      "mortgage_principal" => "mortgage_payable",
      "escrow_funding" => "escrow_asset"
    }.freeze

    LINE_MAPPING = MAPPING.merge(NON_EXPENSE_LINE_MAPPINGS).freeze
    LINE_KINDS = LINE_MAPPING.keys.freeze

    LINE_LABELS = {
      "mortgage_principal" => "Mortgage Principal",
      "escrow_funding" => "Lender Escrow Funding"
    }.freeze

    def self.account_key_for(expense_kind)
      key = expense_kind.to_s
      LINE_MAPPING.fetch(key) do
        raise UnknownExpenseKindError, "No accounting mapping defined for expense kind '#{expense_kind}'"
      end
    end

    def self.supported_kinds
      MAPPING.keys
    end

    def self.supported_line_kinds
      LINE_KINDS
    end

    def self.line_kind_label(line_kind)
      key = line_kind.to_s
      LINE_LABELS[key] || key.titleize
    end
  end
end
