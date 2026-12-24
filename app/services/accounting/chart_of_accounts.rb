module Accounting
  class ChartOfAccounts
    class AccountTypeMismatchError < StandardError; end

    SYSTEM_ACCOUNTS = [
      { key: "cash", name: "Cash", account_type: "asset", account_subtype: "operating_cash" }.freeze,
      { key: "escrow_asset", name: "Lender Escrow", account_type: "asset", account_subtype: "system" }.freeze,
      { key: "fixed_assets", name: "Fixed Assets", account_type: "asset", account_subtype: "system" }.freeze,
      { key: "accumulated_depreciation", name: "Accumulated Depreciation", account_type: "asset", account_subtype: "system" }.freeze,
      { key: "tenant_receivable", name: "Tenant Receivable", account_type: "asset", account_subtype: "system" }.freeze,
      { key: "security_deposits_held", name: "Security Deposits Held", account_type: "liability", account_subtype: "system" }.freeze,
      { key: "mortgage_payable", name: "Mortgage Payable", account_type: "liability", account_subtype: "system" }.freeze,
      { key: "rental_income", name: "Rental Income", account_type: "income", account_subtype: "system" }.freeze,
      { key: "late_fee_income", name: "Late Fee Income", account_type: "income", account_subtype: "system" }.freeze,
      { key: "reimbursement_income", name: "Reimbursement Income", account_type: "income", account_subtype: "system" }.freeze,
      { key: "other_tenant_income", name: "Other Tenant Income", account_type: "income", account_subtype: "system" }.freeze,
      { key: "expense_advertising", name: "Advertising", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_auto_travel", name: "Auto and Travel", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_cleaning_maintenance", name: "Cleaning and Maintenance", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_commissions", name: "Commissions", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_insurance", name: "Insurance", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_legal_professional", name: "Legal and Professional", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_management", name: "Management", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_mortgage_interest", name: "Mortgage Interest", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_other_interest", name: "Other Interest", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_repairs", name: "Repairs", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_supplies", name: "Supplies", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_taxes", name: "Taxes", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_utilities", name: "Utilities", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_depreciation", name: "Depreciation Expense", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "expense_other", name: "Other Expense", account_type: "expense", account_subtype: "system" }.freeze,
      { key: "opening_balance_equity", name: "Opening Balance Equity", account_type: "equity", account_subtype: "system" }.freeze
    ].freeze

    SYSTEM_KEYS = SYSTEM_ACCOUNTS.map { |defn| defn[:key] }.freeze

    def self.ensure_for(entity)
      new(entity).ensure_accounts
    end

    def initialize(entity)
      @entity = entity
    end

    def ensure_accounts
      existing_accounts = entity.accounts.reload.index_by(&:key) # : Hash[String, Account]

      Account.transaction do
        SYSTEM_ACCOUNTS.each do |defn|
          key = defn[:key]
          account_type = defn[:account_type]
          name = defn[:name]

          existing = existing_accounts[key]
          if existing
            if existing.account_type != account_type
              raise AccountTypeMismatchError,
                    "Account '#{key}' for entity #{entity.id} has type '#{existing.account_type}', expected '#{account_type}'"
            end
          else
            created = entity.accounts.create!(
              key: key,
              name: name,
              account_type: account_type,
              account_subtype: defn[:account_subtype],
              active: true
            )
            existing_accounts[key] = created
          end
        end
      end

      entity.accounts.where(key: SYSTEM_KEYS)
    end

    private

      attr_reader :entity
  end
end
