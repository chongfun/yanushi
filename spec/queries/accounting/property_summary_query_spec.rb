require "rails_helper"

RSpec.describe Accounting::PropertySummaryQuery do
  let(:user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, agreement_type: "month_to_month", commencement_date: Date.new(2025, 1, 1), termination_date: nil) }
  let!(:rent_term) do
    create(:rent_term, tenancy: tenancy, amount_cents: 200_000, effective_from: Date.new(2025, 1, 1), effective_until: nil)
  end
  let(:party) { create(:party, entity: user) }

  before do
    Accounting::ChartOfAccounts.ensure_for(user)
  end

  describe ".call and calculations" do
    it "computes cash in/out, accrual income, operating expenses, and as-of balances" do
      # 1. Rent charge: +$2,000 AR, -$2,000 Income (Accrual income recognized: $2,000, Cash: $0)
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 200_000,
        charge_date: Date.new(2026, 1, 1)
      )

      # 2. Payment: +$1,500 Cash, -$1,500 AR (Cash in: $1,500)
      Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 150_000,
        received_on: Date.new(2026, 1, 5),
        payment_method: "zelle"
      )

      # 3. Expense: +$300 Repairs Expense, -$300 Cash (Operating expense: $300, Cash out: $300)
      Expenses::CreateService.call(
        property: property,
        expense_kind: "repairs",
        paid_on: Date.new(2026, 1, 10),
        amount_cents: 30_000
      )

      # 4. Deposit received: +$1,000 Cash, -$1,000 Security Deposits Held (Cash in: $1,000, Deposit liability: $1,000)
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit,
        party: party,
        amount_cents: 100_000,
        occurred_on: Date.new(2026, 1, 2)
      )

      summary = described_class.call(property: property, year: 2026)

      # Cash movement
      expect(summary.net_cash_movement_cents).to eq(220_000) # $1,500 rent + $1,000 deposit - $300 repairs
      expect(summary.net_cash_movement_cents).to eq(220_000)

      # Accrual income & expense
      expect(summary.income_recognized_cents).to eq(200_000) # Only $2,000 rent charge, NOT deposit!
      expect(summary.operating_expenses_cents).to eq(30_000)
      expect(summary.net_operating_income_cents).to eq(170_000)

      # Closing balances
      expect(summary.tenant_receivable_cents).to eq(50_000) # $2,000 charge - $1,500 payment = $500
      expect(summary.security_deposits_held_cents).to eq(100_000) # $1,000 deposit held
      expect(summary.income_recognized_cents).to eq(200_000)
      expect(summary.operating_expenses_cents).to eq(30_000)
      expect(summary.net_operating_income_cents).to eq(170_000)
      expect(summary.tenant_receivable_cents).to eq(50_000)
      expect(summary.security_deposits_held_cents).to eq(100_000)
    end

    it "calculates exact net cash when receipt corrections occur without gross reversal distortion" do
      # 1. Original Receipt: $1,500
      rec_res = Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 150_000,
        received_on: Date.new(2026, 1, 5),
        payment_method: "check"
      )
      receipt = rec_res.value!.data[:receipt]

      # 2. Correct to $1,600 (Reverses $1,500 and creates $1,600)
      Receipts::CorrectService.call(
        receipt: receipt,
        amount_cents: 160_000,
        received_on: Date.new(2026, 1, 5),
        payment_method: "check"
      )

      summary = described_class.call(property: property, year: 2026)
      expect(summary.net_cash_movement_cents).to eq(160_000)
      expect(summary.net_cash_movement_cents).to eq(160_000)
    end

    it "bounds from-only queries to today so future-dated entries are excluded and reconcile with closing balances" do
      # Both charges carry an explicit service period. A rent charge otherwise
      # takes the month of its charge date, and on the 11th through the 20th
      # "10 days ago" and "10 days from now" are the same month, so the two
      # collide on the one-live-rent-charge-per-period index and the example
      # fails for a third of every month.
      last_period = Date.current.beginning_of_month - 1.month
      next_period = Date.current.beginning_of_month + 1.month

      # Past charge, 10 days ago
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 200_000,
        charge_date: Date.current - 10.days,
        service_period_start: last_period
      )

      # Future charge 10 days in the future
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 200_000,
        charge_date: Date.current + 10.days,
        service_period_start: next_period
      )

      from_only_summary = described_class.call(property: property, from: Date.current - 20.days)

      # Period income should only include the past charge up to Date.current
      expect(from_only_summary.income_recognized_cents).to eq(200_000)
      expect(from_only_summary.tenant_receivable_cents).to eq(200_000)
    end

    it "calculates negative income recognized in reversal-only periods" do
      # 2025: Late fee charged ($50)
      charge_res = Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "late_fee",
        amount_cents: 5_000,
        charge_date: Date.new(2025, 12, 1)
      )
      charge = charge_res.value!.data[:charge]

      # 2026: Waived/voided in 2026
      Charges::VoidService.call(
        charge: charge,
        occurred_on: Date.new(2026, 1, 15)
      )

      summary_2026 = described_class.call(property: property, year: 2026)
      expect(summary_2026.income_recognized_cents).to eq(-5_000)
      expect(summary_2026.income_recognized_cents).to eq(-5000)
    end

    it "handles reversals correctly without double counting" do
      # Expense created and voided
      exp_res = Expenses::CreateService.call(
        property: property,
        expense_kind: "repairs",
        paid_on: Date.new(2026, 1, 10),
        amount_cents: 30_000
      )
      exp = exp_res.value!.data[:expense]
      Expenses::VoidService.call(expense: exp)

      summary = described_class.call(property: property, year: 2026)
      expect(summary.operating_expenses_cents).to eq(0)
      expect(summary.net_cash_movement_cents).to eq(0)
    end

    it "handles nil property and partial date range filters" do
      nil_summary = described_class.call(property: nil)
      expect(nil_summary.net_cash_movement_cents).to eq(0)

      Expenses::CreateService.call(
        property: property,
        expense_kind: "repairs",
        paid_on: Date.new(2026, 1, 10),
        amount_cents: 30_000
      )

      from_only = described_class.call(property: property, from: Date.new(2026, 1, 1))
      expect(from_only.operating_expenses_cents).to eq(30_000)

      from_only_dr = described_class.call(property: property, date_range: Accounting::DateRange.new(from: Date.new(2026, 1, 1), through: nil))
      expect(from_only_dr.operating_expenses_cents).to eq(30_000)

      through_only = described_class.call(property: property, through: Date.new(2026, 12, 31))
      expect(through_only.operating_expenses_cents).to eq(30_000)

      all_time = described_class.call(property: property, date_range: Accounting::DateRange.new(from: nil, through: nil))
      expect(all_time.operating_expenses_cents).to eq(30_000)

      invalid_summary = described_class.call(
        property: property,
        date_range: Accounting::DateRange.parse(from: "2026-12-31", through: "2026-01-01")
      )
      expect(invalid_summary.operating_expenses_cents).to eq(0)
      expect(invalid_summary.net_cash_movement_cents).to eq(0)
      expect(invalid_summary.tenant_receivable_cents).to eq(0)
      expect(invalid_summary.security_deposits_held_cents).to eq(0)
    end

    it "excludes future-dated charges in an all-time range so period activity reconciles with closing balances" do
      # Explicit, distinct service periods: see the note above, "10 days ago"
      # and "10 days from now" share a month for a third of every month.
      # Past charge 10 days ago ($1,000)
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 100_000,
        charge_date: Date.current - 10.days,
        service_period_start: Date.current.beginning_of_month - 1.month
      )

      # Future charge 10 days in the future ($2,000)
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 200_000,
        charge_date: Date.current + 10.days,
        service_period_start: Date.current.beginning_of_month + 1.month
      )

      all_time_range = Accounting::DateRange.new(from: nil, through: nil)
      summary = described_class.call(property: property, date_range: all_time_range)

      expect(summary.income_recognized_cents).to eq(100_000)
      expect(summary.tenant_receivable_change_cents).to eq(100_000)
      expect(summary.tenant_receivable_cents).to eq(100_000)
    end

    it "excludes mortgage and other interest from operating expenses in Net Operating Income" do
      # 1. Rental income: $2,000
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 200_000,
        charge_date: Date.new(2026, 1, 1)
      )

      # 2. Repairs (operating expense): $300
      Expenses::CreateService.call(
        property: property,
        expense_kind: "repairs",
        paid_on: Date.new(2026, 1, 10),
        amount_cents: 30_000
      )

      # 3. Mortgage interest (financing expense): $1,000
      Expenses::CreateService.call(
        property: property,
        expense_kind: "mortgage_interest",
        paid_on: Date.new(2026, 1, 15),
        amount_cents: 100_000
      )

      # 4. Other interest (financing expense): $200
      Expenses::CreateService.call(
        property: property,
        expense_kind: "other_interest",
        paid_on: Date.new(2026, 1, 16),
        amount_cents: 20_000
      )

      summary = described_class.call(property: property, year: 2026)

      # NOI before financing: $2,000 - $300 = $1,700
      expect(summary.income_recognized_cents).to eq(200_000)
      expect(summary.operating_expenses_cents).to eq(30_000)
      expect(summary.interest_expenses_cents).to eq(120_000)
      expect(summary.net_operating_income_cents).to eq(170_000)
      expect(summary.total_expenses_cents).to eq(150_000)
      expect(summary.net_income_cents).to eq(50_000)

      expect(summary.income_recognized_cents).to eq(200_000)
      expect(summary.operating_expenses_cents).to eq(30_000)
      expect(summary.interest_expenses_cents).to eq(120_000)
      expect(summary.net_operating_income_cents).to eq(170_000)
      expect(summary.total_expenses_cents).to eq(150_000)
      expect(summary.net_income_cents).to eq(50_000)
    end

    it "handles other asset/liability account keys, missing accounts, and empty summaries safely" do
      entry = create(:journal_entry, entity: user, occurred_on: Date.new(2026, 3, 1), event_type: "manual")
      other_asset = create(:account, entity: user, key: "other_asset", account_type: "asset")
      other_liability = create(:account, entity: user, key: "other_liability", account_type: "liability")
      create(:posting, journal_entry: entry, property: property, amount_cents: 10_000, account: other_asset)
      create(:posting, journal_entry: entry, property: property, amount_cents: -10_000, account: other_liability)

      summary = described_class.call(property: property, year: 2026)
      expect(summary.net_cash_movement_cents).to eq(0)
      expect(summary.tenant_receivable_change_cents).to eq(0)
      expect(summary.security_deposit_liability_change_cents).to eq(0)

      summary_nil_prop = described_class.call(property: nil, year: 2026)
      expect(summary_nil_prop.net_cash_movement_cents).to eq(0)
      expect(summary_nil_prop.net_operating_income_cents).to eq(0)
      expect(summary_nil_prop.expenses_by_account).to eq({})

      invalid_range = Accounting::DateRange.new(from: Date.new(2026, 5, 1), through: Date.new(2026, 1, 1))
      summary_invalid = described_class.call(property: property, date_range: invalid_range)
      expect(summary_invalid.net_cash_movement_cents).to eq(0)
    end

    it "aggregates in at most 2 SQL queries without instantiating Posting records and tracks depreciation" do
      Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 200_000,
        charge_date: Date.new(2026, 1, 1)
      )
      Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 200_000,
        received_on: Date.new(2026, 1, 5),
        payment_method: "check"
      )
      Expenses::CreateService.call(
        property: property,
        expense_kind: "repairs",
        paid_on: Date.new(2026, 1, 10),
        amount_cents: 30_000
      )
      asset_res = CapitalAssets::CreateService.call(
        property: property,
        description: "Appliances",
        asset_class: "appliance_equipment",
        placed_in_service_on: Date.new(2026, 1, 1),
        cost_cents: 100_000,
        recovery_years: 5
      )
      DepreciationEntries::CreateService.call(
        capital_asset: asset_res.value!.data[:capital_asset],
        tax_year: 2026,
        amount_cents: 20_000,
        occurred_on: Date.new(2026, 1, 15)
      )

      sql_count = 0
      subscription = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        sql_count += 1 unless payload[:name].to_s.match?(/SCHEMA|TRANSACTION/)
      end

      allow(Posting).to receive(:instantiate).and_call_original
      summary = described_class.call(property: property, year: 2026)
      ActiveSupport::Notifications.unsubscribe(subscription)

      expect(Posting).not_to have_received(:instantiate)
      expect(sql_count).to be <= 2
      expect(summary.depreciation_expenses_cents).to eq(20_000)
      expect(summary.operating_expenses_cents).to eq(30_000)
      expect(summary.total_expenses_cents).to eq(50_000)
      expect(summary.net_operating_income_cents).to eq(170_000)
      expect(summary.net_income_cents).to eq(150_000)
    end
  end


  it "counts an opening receivable as owed, not as income or cash" do
    Accounting::OpeningBalances::CreateService.call(
      entity: user,
      account: user.accounts.find_by!(key: "tenant_receivable"),
      direction: "debit",
      occurred_on: Date.new(2026, 1, 1),
      amount_cents: 120_000,
      tenancy: tenancy,
      party: party
    ).value!

    expect(described_class.call(property: property, year: 2026)).to have_attributes(
      tenant_receivable_cents: 120_000,
      income_recognized_cents: 0,
      operating_expenses_cents: 0,
      net_cash_movement_cents: 0
    )
  end
end
