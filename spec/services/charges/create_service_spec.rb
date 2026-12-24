require "rails_helper"

RSpec.describe Charges::CreateService do
  let(:user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) do
    create(:tenancy,
      rentable_unit: unit,
      commencement_date: Date.new(2026, 1, 1),
      termination_date: Date.new(2026, 12, 31)
    )
  end

  describe ".call" do
    it "atomically creates and posts a Charge, marking it posted" do
      result = described_class.call(
        tenancy: tenancy,
        charge_kind: "late_fee",
        amount_cents: 7500,
        charge_date: Date.new(2026, 5, 10),
        due_on: Date.new(2026, 5, 10),
        description: "Late fee for May"
      )

      expect(result).to be_success
      charge = result.value!.data[:charge]
      entry = result.value!.data[:journal_entry]

      expect(charge.persisted?).to be true
      expect(charge.posted?).to be true
      expect(charge.posted_at).to eq(entry.posted_at)
      expect(charge.amount_cents).to eq(7500)
      expect(entry.source).to eq(charge)
    end

    it "accepts dollar amount as a string or numeric" do
      result = described_class.call(
        tenancy: tenancy,
        charge_kind: "other",
        amount: "150.25",
        charge_date: Date.new(2026, 5, 10),
        due_on: Date.new(2026, 5, 10)
      )

      expect(result).to be_success
      expect(result.value!.data[:charge].amount_cents).to eq(15_025)
    end

    it "creates rent charge using active rent term by default" do
      create(:rent_term, tenancy: tenancy, amount_cents: 100_000, effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 12, 31))

      result = described_class.call(
        tenancy: tenancy,
        charge_kind: "rent",
        amount_cents: 100_000,
        charge_date: Date.new(2026, 6, 1)
      )
      expect(result).to be_success
      charge = result.value!.data[:charge]
      expect(charge.rent_term).to be_present
      expect(charge.service_period_start).to eq(Date.new(2026, 6, 1))
      expect(charge.service_period_end).to eq(Date.new(2026, 6, 30))
    end

    it "rejects invalid amounts and non-integer amount_cents" do
      expect(described_class.call(tenancy: tenancy, charge_kind: "other", amount: "0")).to be_failure
      expect(described_class.call(tenancy: tenancy, charge_kind: "other", amount: "-10")).to be_failure
      expect(described_class.call(tenancy: tenancy, charge_kind: "other", amount: "invalid")).to be_failure
      expect(described_class.call(tenancy: tenancy, charge_kind: "other", amount_cents: "5000")).to be_failure
    end

    it "names the amount as the field when it can't be used" do
      [ { amount: "0" }, { amount: "invalid" }, { amount_cents: 0 }, { amount_cents: "5000" } ].each do |input|
        result = described_class.call(tenancy: tenancy, charge_kind: "other", **input)

        expect(result.failure.code).to eq(:invalid_amount)
        expect(result.failure.field).to eq(:amount)
      end
    end

    it "names the charge date as the field when its period is closed" do
      user.update!(books_closed_through: Date.new(2026, 5, 31))

      result = described_class.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 5000, charge_date: Date.new(2026, 5, 10)
      )

      expect(result.failure.code).to eq(:period_closed)
      expect(result.failure.field).to eq(:charge_date)
    end

    it "rolls back Charge creation if posting fails" do
      allow(Accounting::PostEntryService).to receive(:call).and_return(
        ServiceResult.failure(error: "Posting rejected", code: :posting_failed)
      )

      expect {
        result = described_class.call(
          tenancy: tenancy,
          charge_kind: "other",
          amount_cents: 5000
        )
        expect(result).to be_failure
        expect(result.failure.code).to eq(:posting_failed)
        expect(result.failure.field).to be_nil
      }.not_to change(Charge, :count)
    end

    it "returns validation failure without posting if Charge is invalid" do
      expect {
        result = described_class.call(
          tenancy: tenancy,
          charge_kind: "other",
          amount_cents: -500
        )
        expect(result).to be_failure
        expect(result.failure.code).to eq(:invalid_amount)
      }.not_to change(Charge, :count)

      expect {
        result = described_class.call(
          tenancy: tenancy,
          charge_kind: "other",
          amount_cents: "5000"
        )
        expect(result).to be_failure
        expect(result.failure.code).to eq(:invalid_amount)
      }.not_to change(Charge, :count)

      expect {
        result = described_class.call(
          tenancy: tenancy,
          charge_kind: "other",
          amount: "-50.00"
        )
        expect(result).to be_failure
        expect(result.failure.code).to eq(:invalid_amount)
      }.not_to change(Charge, :count)

      expect {
        result = described_class.call(
          tenancy: tenancy,
          charge_kind: "other",
          amount: "invalid-amount"
        )
        expect(result).to be_failure
        expect(result.failure.code).to eq(:invalid_amount)
      }.not_to change(Charge, :count)

      expect {
        result = described_class.call(
          tenancy: tenancy,
          charge_kind: "rent",
          amount_cents: 5000,
          rent_term: nil # Invalid for rent charge
        )
        expect(result).to be_failure
        expect(result.failure.code).to eq(:validation_error)
      }.not_to change(Charge, :count)

      expect(JournalEntry.count).to eq(0)
    end

    it "rejects direct creation of reimbursement charge with mismatched unit expense" do
      other_unit = create(:rentable_unit, property: property, name: "Unit B")
      unit_b_expense = create(:expense, :posted, property: property, rentable_unit: other_unit, amount_cents: 10_000)

      expect {
        result = described_class.call(
          tenancy: tenancy, # tenancy is on Unit A
          charge_kind: "reimbursement",
          source_expense: unit_b_expense,
          amount_cents: 5000,
          charge_date: Date.current
        )
        expect(result).to be_failure
        expect(result.failure.code).to eq(:validation_error)
        expect(result.failure.error).to include("scoped to the same unit")
      }.not_to change(Charge, :count)

      expect(JournalEntry.count).to eq(0)
    end

    it "posts a numeric dollar amount to the cent" do
      result = described_class.call(
        tenancy: tenancy, charge_kind: "other", amount: 150.25, charge_date: Date.new(2026, 5, 10)
      )

      expect(result).to be_success
      expect(result.value!.data[:charge].amount_cents).to eq(15_025)
      expect(result.value!.data[:journal_entry].postings.pluck(:amount_cents)).to contain_exactly(15_025, -15_025)
    end

    it "reports missing or unreadable input as validation errors without saving a charge" do
      expect {
        no_amount = described_class.call(tenancy: tenancy, charge_kind: "other", charge_date: Date.new(2026, 5, 10))
        expect(no_amount).to be_failure
        expect(no_amount.failure.code).to eq(:validation_error)
        expect(no_amount.failure.data[:charge].errors).to include(:amount_cents)

        bad_date = described_class.call(tenancy: tenancy, charge_kind: "rent", amount_cents: 100_000, charge_date: "not a date")
        expect(bad_date).to be_failure
        expect(bad_date.failure.code).to eq(:validation_error)
        expect(bad_date.failure.data[:charge].errors).to include(:charge_date, :service_period_start, :service_period_end)

        no_tenancy = described_class.call(tenancy: nil, charge_kind: "rent", amount_cents: 100_000, charge_date: Date.new(2026, 5, 1))
        expect(no_tenancy).to be_failure
        expect(no_tenancy.failure.code).to eq(:validation_error)
        expect(no_tenancy.failure.data[:charge].errors).to include(:tenancy, :rent_term)
      }.not_to change(Charge, :count)
    end
  end
end
