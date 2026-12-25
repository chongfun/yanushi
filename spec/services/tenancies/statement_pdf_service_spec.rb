require "rails_helper"

RSpec.describe Tenancies::StatementPdfService, type: :service do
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

  def statement(range = date_range)
    Accounting::TenantReceivableActivityQuery.call(tenancy: tenancy, date_range: range)
  end

  def charge_rent(cents: 150_000, on: Date.new(2026, 1, 1))
    Charges::CreateService.call(tenancy: tenancy, charge_kind: "rent", amount_cents: cents, charge_date: on)
  end

  describe ".call" do
    it "renders a real PDF for the account view" do
      charge_rent
      Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: party,
        amount_cents: 100_000,
        received_on: Date.new(2026, 1, 5),
        payment_method: "check"
      )

      pdf = described_class.call(tenancy: tenancy, date_range: date_range, statement: statement)

      expect(pdf).to start_with("%PDF-")
      expect(pdf.bytesize).to be > 1_000
    end

    it "renders a real PDF for the all-activity view" do
      charge_rent

      pdf = described_class.call(
        tenancy: tenancy,
        date_range: date_range,
        activity_rows: Accounting::TenancyActivityQuery.call(tenancy: tenancy, date_range: date_range)
      )

      expect(pdf).to start_with("%PDF-")
    end

    it "renders text Prawn's built-in fonts cannot draw instead of failing the download" do
      property.update!(address: "北京路 5 号")
      charge_rent

      pdf = described_class.call(tenancy: tenancy, date_range: date_range, statement: statement)

      expect(pdf).to start_with("%PDF-")
    end
  end

  describe "document contents" do
    include ActiveSupport::Testing::TimeHelpers

    def pay(cents, on: Date.new(2026, 1, 5))
      Receipts::CreateService.call(
        tenancy: tenancy, payer_party: party, amount_cents: cents, received_on: on, payment_method: "check"
      ).value!.data[:receipt]
    end

    def account_runs(range = date_range)
      pdf_text_runs(described_class.call(tenancy: tenancy, date_range: range, statement: statement(range)))
    end

    def activity_runs(rows = Accounting::TenancyActivityQuery.call(tenancy: tenancy, date_range: date_range))
      pdf_text_runs(described_class.call(tenancy: tenancy, date_range: date_range, activity_rows: rows))
    end

    # Returns the runs that follow a run, so a spec can read one table row.
    def after(runs, text, count)
      runs[runs.index(text) + 1, count]
    end

    it "opens with the landlord, the document, who it is for and the home" do
      user.update!(tenant_facing_name: "Evergreen Rentals", mailing_address: "84 Maple Avenue", phone_number: "(541) 555-0142")

      expect(account_runs.first(10)).to eq([
        "Evergreen Rentals", "84 Maple Avenue", "(541) 555-0142",
        "Tenant account statement", "Calendar year 2026",
        "Statement for", "Alice Walker",
        "Property", "123 Main St", unit.display_name
      ])
    end

    it "leads with the balance due and shows how the period adds up to it" do
      charge_rent(on: Date.new(2025, 12, 1))
      charge_rent(on: Date.new(2026, 1, 1))
      pay(50_000)

      runs = account_runs

      expect(after(runs, "Balance due", 2)).to eq([ "$2,500.00", "As of Dec 31, 2026" ])
      expect(after(runs, "Summary", 8)).to eq([
        "Previous balance, before Jan 1, 2026", "$1,500.00 due",
        "Charges", "$1,500.00",
        "Payments and credits", "-$500.00",
        "Balance on Dec 31, 2026", "$2,500.00 due"
      ])
    end

    it "leaves out the line for unlisted dates when every entry is listed" do
      charge_rent(on: Date.new(2026, 1, 1))

      expect(account_runs).not_to include(Tenancies::StatementExport::UNLISTED_LABEL)
    end

    it "says a credit balance is a credit" do
      pay(20_000)

      expect(after(account_runs, "Credit balance", 2)).to eq([ "$200.00", "As of Dec 31, 2026" ])
    end

    it "says nothing is due when the account is settled" do
      runs = account_runs

      expect(after(runs, "Nothing due", 2)).to eq([ "$0.00", "As of Dec 31, 2026" ])
      expect(after(runs, "Activity", 1)).to eq([ "No account activity in this period." ])
      expect(runs).not_to include("Date")
    end

    it "lists charges and payments in their own columns, in the page's words" do
      charge_rent(on: Date.new(2026, 1, 1))
      pay(50_000)

      runs = account_runs

      expect(after(runs, "Activity", 5)).to eq([ "Date", "Description", "Charges", "Payments and credits", "Balance" ])
      expect(after(runs, "Jan 1, 2026", 3)).to eq([ "Rent - January 2026", "$1,500.00", "$1,500.00 due" ])
      expect(after(runs, "Jan 5, 2026", 3)).to eq([ "Payment received · Check", "$500.00", "$1,000.00 due" ])
      expect(after(runs, "Total", 2)).to eq([ "$1,500.00", "$500.00" ])
      expect(runs).not_to include(Tenancies::StatementExport::AUDIT_NOTE)
      expect(runs.join).not_to include("−")
    end

    it "keeps a voided payment listed, says it is voided, and shows the reversal" do
      charge_rent(on: Date.new(2026, 1, 1))
      Receipts::VoidService.call(receipt: pay(50_000), reason: "Entered twice")

      runs = account_runs

      expect(runs).to include(Tenancies::StatementExport::AUDIT_NOTE)
      expect(runs.each_cons(4)).to include([ "Payment received · Check", "Voided", "$500.00", "$1,000.00 due" ])
      expect(runs.each_cons(4)).to include([ "Payment reversed", "Entered twice", "-$500.00", "$1,500.00 due" ])
      expect(after(runs, "Total", 2)).to eq([ "$1,500.00", "$0.00" ])
    end

    it "keeps a waived charge listed and counts the waiver against the charges" do
      late_fee = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "late_fee", amount_cents: 5_000, charge_date: Date.new(2026, 1, 2)
      ).value!.data[:charge]
      Charges::VoidService.call(charge: late_fee, occurred_on: Date.new(2026, 1, 15))

      runs = account_runs

      expect(runs).to include("Voided")
      expect(after(runs, "Jan 15, 2026", 1)).to eq([ "Late fee waived" ])
      expect(after(runs, "Total", 2)).to eq([ "$0.00", "$0.00" ])
    end

    it "lists a forgiven charge as a credit" do
      charge = charge_rent(on: Date.new(2026, 1, 1)).value!.data[:charge]
      ChargeWaivers::CreateService.call(charge: charge, amount_cents: 2_500, occurred_on: Date.new(2026, 1, 20), memo: "Goodwill")

      runs = account_runs

      expect(after(runs, "Jan 20, 2026", 4)).to eq([ "Rent forgiven", "Goodwill", "$25.00", "$1,475.00 due" ])
      expect(after(runs, "Total", 2)).to eq([ "$1,500.00", "$25.00" ])
    end

    it "leaves the previous balance out of a statement with no start date" do
      range = Accounting::DateRange.new(from: nil, through: Date.new(2026, 3, 31))

      runs = account_runs(range)

      expect(runs).to include("Through Mar 31, 2026")
      expect(after(runs, "Summary", 2)).to eq([ "Charges", "$0.00" ])
      expect(runs).to include("Balance on Mar 31, 2026")
    end

    it "describes a custom period by both of its dates" do
      range = Accounting::DateRange.new(from: Date.new(2026, 2, 1), through: Date.new(2026, 3, 31))

      expect(account_runs(range)).to include("Feb 1, 2026 through Mar 31, 2026")
    end

    it "closes a statement with no end date on the day it is prepared" do
      travel_to(Time.zone.local(2026, 2, 1, 12)) do
        range = Accounting::DateRange.new(from: Date.new(2026, 1, 1), through: nil)

        expect(account_runs(range)).to include("As of Feb 1, 2026", "Walker Holdings · Prepared Feb 1, 2026")
      end
    end

    it "titles the document and numbers every page" do
      40.times do |n|
        Charges::CreateService.call(tenancy: tenancy, charge_kind: "late_fee", amount_cents: 1_000 + n, charge_date: Date.new(2026, 1, 1) + n)
      end

      data = described_class.call(tenancy: tenancy, date_range: date_range, statement: statement)

      expect(pdf_document(data).trailer.info[:Title]).to eq("Tenant account statement, Calendar year 2026")
      expect(pdf_text_runs(data).grep(/\APage/)).to eq([ "Page 1 of 2", "Page 2 of 2" ])
      expect(pdf_text_runs(data).count("Walker Holdings · Prepared #{Date.current.strftime('%b %-d, %Y')}")).to eq(2)
    end

    it "says the all-activity period is empty when nothing happened" do
      runs = activity_runs([])

      expect(runs).to include("Tenancy financial activity", "Tenant", "No financial activity in this period.")
      expect(runs).not_to include("Balance due", "Summary", "Date")
    end

    it "lists every event with its participant in the all-activity log" do
      charge_rent(on: Date.new(2026, 1, 1))
      Receipts::VoidService.call(receipt: pay(50_000), reason: "Entered twice")

      runs = activity_runs

      expect(after(runs, "Activity", 5)).to eq([ Tenancies::StatementExport::AUDIT_NOTE, "Date", "Event", "Participant", "Amount" ])
      expect(runs.each_cons(4)).to include([ "Correction of payment", "Entered twice", "Alice Walker", "-$500.00" ])
      expect(runs.each_cons(4)).to include([ "Payment", "Check · Voided", "Alice Walker", "$500.00" ])
      expect(runs.each_cons(4)).to include([ "Rent", "January 2026", "—", "$1,500.00" ])
    end

    it "leaves the note about corrections out of a log with none" do
      charge_rent(on: Date.new(2026, 1, 1))

      expect(activity_runs).not_to include(Tenancies::StatementExport::AUDIT_NOTE)
    end

    it "labels a corrected entry in the all-activity log" do
      charge = charge_rent(on: Date.new(2026, 1, 1)).value!.data[:charge]
      Charges::CorrectService.call(charge: charge, amount_cents: 140_000)

      expect(activity_runs.grep(/Corrected\z/)).not_to be_empty
    end
  end
end
