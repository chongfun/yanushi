require "rails_helper"

RSpec.describe Tenancies::StatementCsvService, type: :service do
  let(:user) { create(:entity, name: "Walker Holdings") }
  let(:property) { create(:property, entity: user, address: "123 Main St") }
  let(:unit) { create(:rentable_unit, property: property, name: "Unit 4B") }
  let(:tenancy) do
    create(:tenancy, :month_to_month, rentable_unit: unit, commencement_date: Date.new(2025, 1, 1))
  end
  let!(:rent_term) do
    create(:rent_term, tenancy: tenancy, amount_cents: 150_000, effective_from: Date.new(2025, 1, 1), effective_until: nil)
  end
  let(:party) { create(:party, entity: user, display_name: "Alice Walker") }
  let!(:tenancy_party) do
    create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant",
      effective_from: Date.new(2025, 1, 1), effective_until: nil)
  end
  let(:date_range) { Accounting::DateRange.new(year: 2026) }

  before do
    Accounting::ChartOfAccounts.ensure_for(user)
  end

  def statement
    Accounting::TenantReceivableActivityQuery.call(tenancy: tenancy, date_range: date_range)
  end

  def charge_rent(cents: 150_000, on: Date.new(2026, 1, 1))
    Charges::CreateService.call(tenancy: tenancy, charge_kind: "rent", amount_cents: cents, charge_date: on)
  end

  def parse(csv)
    CSV.parse(csv)
  end

  def pay(cents, on: Date.new(2026, 1, 5))
    Receipts::CreateService.call(
      tenancy: tenancy, payer_party: party, amount_cents: cents, received_on: on, payment_method: "check"
    ).value!.data[:receipt]
  end

  def account_csv(range = date_range)
    result = Accounting::TenantReceivableActivityQuery.call(tenancy: tenancy, date_range: range)
    parse(described_class.call(tenancy: tenancy, date_range: range, statement: result))
  end

  def data_rows(rows, header)
    rows.drop(rows.index(header) + 1)
  end

  describe ".call" do
    it "names the landlord, the tenancy, the period and the totals above the rows" do
      user.update!(tenant_facing_name: "Evergreen Rentals")
      charge_rent(on: Date.new(2025, 12, 1))
      charge_rent(on: Date.new(2026, 1, 1))
      pay(50_000)

      rows = account_csv

      expect(rows.first(11)).to eq([
        [ "Tenant account statement" ],
        [ "Landlord", "Evergreen Rentals" ],
        [ "Tenants", "Alice Walker" ],
        [ "Unit", unit.display_name ],
        [ "Property", "123 Main St" ],
        [ "Period", "Calendar year 2026" ],
        [ "Previous balance", "$1,500.00" ],
        [ "Charges", "$1,500.00" ],
        [ "Payments and credits", "-$500.00" ],
        [ "Balance", "$2,500.00" ],
        [ "Prepared", Date.current.iso8601 ]
      ])
      expect(rows[11]).to eq([ "Note", Tenancies::StatementExport::AUDIT_NOTE ])
    end

    it "leaves out the line for unlisted dates when every entry is listed" do
      charge_rent(on: Date.new(2026, 1, 1))

      expect(account_csv.map(&:first)).not_to include(Tenancies::StatementExport::UNLISTED_LABEL)
    end

    it "leaves the previous balance out of a statement with no start date" do
      rows = account_csv(Accounting::DateRange.new(from: nil, through: Date.new(2026, 3, 31)))

      expect(rows.map(&:first)).not_to include("Previous balance")
      expect(rows).to include([ "Charges", "$0.00" ], [ "Balance", "$0.00" ])
    end

    it "writes charges and payments in their own columns, in the PDF's words" do
      charge_rent(on: Date.new(2026, 1, 1))
      pay(50_000)

      data = data_rows(account_csv, described_class::ACCOUNT_COLUMNS)

      expect(described_class::ACCOUNT_COLUMNS).to eq([ "Date", "Description", "Detail", "Status", "Charges", "Payments and credits", "Balance" ])
      expect(data).to eq([
        [ "2026-01-01", "Rent - January 2026", "", "Active", "$1,500.00", "", "$1,500.00" ],
        [ "2026-01-05", "Payment received · Check", "", "Active", "", "$500.00", "$1,000.00" ]
      ])
    end

    it "keeps a voided payment, says it is voided, and shows the reversal" do
      charge_rent(on: Date.new(2026, 1, 1))
      Receipts::VoidService.call(receipt: pay(50_000), reason: "Entered twice")

      data = data_rows(account_csv, described_class::ACCOUNT_COLUMNS)

      expect(data.last(2)).to eq([
        [ "2026-01-05", "Payment received · Check", "", "Voided", "", "$500.00", "$1,000.00" ],
        [ "2026-01-05", "Payment reversed", "Entered twice", "Active", "", "-$500.00", "$1,500.00" ]
      ])
    end

    it "keeps a waived charge and marks its status so it can be filtered, not lost" do
      late_fee = Charges::CreateService.call(
        tenancy: tenancy,
        charge_kind: "late_fee",
        amount_cents: 5_000,
        charge_date: Date.new(2026, 1, 2)
      ).value!.data[:charge]
      Charges::VoidService.call(charge: late_fee, occurred_on: Date.new(2026, 1, 15))

      data = data_rows(account_csv, described_class::ACCOUNT_COLUMNS)

      expect(data.map { |row| row[3] }).to eq([ "Voided", "Active" ])
      expect(data.last.values_at(0, 1, 4, 5)).to eq([ "2026-01-15", "Late fee waived", "-$50.00", "" ])
    end

    it "still names the tenancy and the totals when the period has no activity" do
      rows = account_csv

      expect(rows).to include([ "Previous balance", "$0.00" ], [ "Balance", "$0.00" ])
      expect(rows.last).to eq(described_class::ACCOUNT_COLUMNS)
    end

    it "writes the all-activity log with each event, its detail and its participant" do
      charge_rent(on: Date.new(2026, 1, 1))
      pay(50_000)

      csv = described_class.call(
        tenancy: tenancy,
        date_range: date_range,
        activity_rows: Accounting::TenancyActivityQuery.call(tenancy: tenancy, date_range: date_range)
      )
      rows = parse(csv)

      expect(rows.first).to eq([ "Tenancy financial activity" ])
      expect(rows.map(&:first)).not_to include("Previous balance", "Charges", "Balance")
      expect(data_rows(rows, [ "Date", "Event", "Detail", "Participant", "Status", "Amount" ])).to eq([
        [ "2026-01-05", "Payment", "Check", "Alice Walker", "Active", "$500.00" ],
        [ "2026-01-01", "Rent", "January 2026", "—", "Active", "$1,500.00" ]
      ])
      expect(csv).not_to include("−")
    end

    # A spreadsheet evaluates a cell that begins with =, +, -, or @, so any
    # cell carrying a name someone typed has to reach Excel as literal text.
    describe "spreadsheet formula neutralization" do
      it "makes a description that looks like a formula literal text" do
        [ '=HYPERLINK("https://example.invalid","Alice")', "+1+1", "-2+3", "@SUM(A1)" ].each do |payload|
          Charges::CreateService.call(
            tenancy: tenancy,
            charge_kind: "other",
            amount_cents: 1_000,
            charge_date: Date.new(2026, 2, 1),
            description: payload
          )
        end

        csv = described_class.call(tenancy: tenancy, date_range: date_range, statement: statement)
        cells = parse(csv).flatten.compact

        [ "=", "+", "@" ].each do |trigger|
          expect(cells.none? { |cell| cell.start_with?(trigger) }).to be true
        end
        expect(cells).to include("'" + '=HYPERLINK("https://example.invalid","Alice")')
        expect(cells).to include("'@SUM(A1)")
        expect(cells).to include("'-2+3")
      end

      it "makes a payer name and a property address that look like formulas literal text" do
        formula_party = create(:party, entity: user, display_name: "=cmd|' /C calc'!A0")
        formula_property = create(:property, entity: user, address: "@10 Formula Way")
        formula_unit = create(:rentable_unit, property: formula_property, name: "=Unit")
        formula_tenancy = create(
          :tenancy,
          rentable_unit: formula_unit,
          commencement_date: Date.new(2026, 1, 1),
          termination_date: Date.new(2026, 12, 31),
          agreement_type: "fixed_term"
        )
        create(:tenancy_party, tenancy: formula_tenancy, party: formula_party, role: "tenant", effective_from: Date.new(2026, 1, 1))

        csv = described_class.call(
          tenancy: formula_tenancy,
          date_range: date_range,
          statement: Accounting::TenantReceivableActivityQuery.call(tenancy: formula_tenancy, date_range: date_range)
        )
        cells = parse(csv).flatten.compact

        expect(cells.none? { |cell| cell.start_with?("=", "@") }).to be true
        expect(cells).to include("'=cmd|' /C calc'!A0")
        expect(cells).to include("'@10 Formula Way")
        expect(cells).to include("'#{formula_unit.display_name}")
      end

      it "leaves negative money as a number a spreadsheet can still total" do
        charge_rent(cents: 100_000, on: Date.new(2026, 1, 1))
        Receipts::CreateService.call(
          tenancy: tenancy,
          payer_party: party,
          amount_cents: 40_000,
          received_on: Date.new(2026, 1, 5),
          payment_method: "check"
        )

        csv = described_class.call(tenancy: tenancy, date_range: date_range, statement: statement)

        expect(csv).to include("-$400.00")
        expect(csv).not_to include("'-$400.00")
      end
    end
  end
end
