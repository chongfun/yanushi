require "rails_helper"

RSpec.describe Charges::PostService do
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
  let(:rent_term) do
    create(:rent_term,
      tenancy: tenancy,
      amount_cents: 200_000,
      effective_from: Date.new(2026, 1, 1),
      effective_until: Date.new(2026, 12, 31)
    )
  end

  describe ".call" do
    it "posts a rent charge to Tenant Receivable and Rental Income with tenancy dimensions" do
      charge = create(:charge, :rent_charge,
        tenancy: tenancy,
        rent_term: rent_term,
        amount_cents: 200_000,
        charge_date: Date.new(2026, 5, 1),
        due_on: Date.new(2026, 5, 1),
        service_period_start: Date.new(2026, 5, 1),
        service_period_end: Date.new(2026, 5, 31)
      )

      result = described_class.call(charge: charge)
      expect(result).to be_success

      entry = result.value!.data[:journal_entry]
      expect(entry.event_type).to eq("charge_posted")
      expect(entry.source).to eq(charge)
      expect(entry.occurred_on).to eq(Date.new(2026, 5, 1))
      expect(entry.postings.sum(:amount_cents)).to eq(0)

      dr = entry.postings.find_by(amount_cents: 200_000)
      cr = entry.postings.find_by(amount_cents: -200_000)

      expect(dr.account.key).to eq("tenant_receivable")
      expect(dr.tenancy_id).to eq(tenancy.id)
      expect(dr.rentable_unit_id).to eq(unit.id)
      expect(dr.property_id).to eq(property.id)

      expect(cr.account.key).to eq("rental_income")
      expect(cr.tenancy_id).to eq(tenancy.id)
      expect(cr.rentable_unit_id).to eq(unit.id)
      expect(cr.property_id).to eq(property.id)
    end

    it "posts a late fee charge to Tenant Receivable and Late Fee Income" do
      charge = create(:charge, :late_fee_charge,
        tenancy: tenancy,
        amount_cents: 5000,
        charge_date: Date.new(2026, 5, 10),
        due_on: Date.new(2026, 5, 10)
      )

      result = described_class.call(charge: charge)
      expect(result).to be_success

      entry = result.value!.data[:journal_entry]
      dr = entry.postings.find_by(amount_cents: 5000)
      cr = entry.postings.find_by(amount_cents: -5000)

      expect(dr.account.key).to eq("tenant_receivable")
      expect(cr.account.key).to eq("late_fee_income")
    end

    it "posts a reimbursement charge to Tenant Receivable and Reimbursement Income" do
      expense = create(:expense, property: property, amount: 300)
      charge = create(:charge, :reimbursement_charge,
        tenancy: tenancy,
        source_expense: expense,
        amount_cents: 30_000,
        charge_date: Date.new(2026, 5, 5),
        due_on: Date.new(2026, 5, 5)
      )

      result = described_class.call(charge: charge)
      expect(result).to be_success

      entry = result.value!.data[:journal_entry]
      dr = entry.postings.find_by(amount_cents: 30_000)
      cr = entry.postings.find_by(amount_cents: -30_000)

      expect(dr.account.key).to eq("tenant_receivable")
      expect(cr.account.key).to eq("reimbursement_income")
    end

    it "posts an other charge to Tenant Receivable and Other Tenant Income" do
      charge = create(:charge, :other_charge,
        tenancy: tenancy,
        amount_cents: 2500,
        charge_date: Date.new(2026, 5, 12),
        due_on: Date.new(2026, 5, 12)
      )

      result = described_class.call(charge: charge)
      expect(result).to be_success

      entry = result.value!.data[:journal_entry]
      dr = entry.postings.find_by(amount_cents: 2500)
      cr = entry.postings.find_by(amount_cents: -2500)

      expect(dr.account.key).to eq("tenant_receivable")
      expect(cr.account.key).to eq("other_tenant_income")
    end

    it "is idempotent on repeated calls" do
      charge = create(:charge, :other_charge, tenancy: tenancy, amount_cents: 2500)

      result1 = described_class.call(charge: charge)
      expect(result1).to be_success

      expect {
        result2 = described_class.call(charge: charge)
        expect(result2).to be_success
        expect(result2.value!.data[:journal_entry].id).to eq(result1.value!.data[:journal_entry].id)
      }.not_to change(JournalEntry, :count)
    end

    it "rejects posting a voided charge" do
      charge = create(:charge, :other_charge, :voided_charge, tenancy: tenancy)
      result = described_class.call(charge: charge)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:invalid_state)
    end

    it "rejects unpersisted charge and invalid charge kind" do
      expect(described_class.call(charge: Charge.new)).to be_failure
      expect(described_class.call(charge: Charge.new).failure.code).to eq(:invalid_source)

      charge = create(:charge, :other_charge, tenancy: tenancy)
      allow(charge).to receive(:charge_kind).and_return("unknown_kind")
      result = described_class.call(charge: charge)
      expect(result).to be_failure
      expect(result.failure.code).to eq(:invalid_input)
    end

    it "formats default descriptions correctly when description is omitted" do
      # Rent with service_period_start formats Rent - Month Year
      rent_charge = create(:charge, :rent_charge,
        tenancy: tenancy,
        rent_term: rent_term,
        description: nil,
        service_period_start: Date.new(2026, 5, 1),
        service_period_end: Date.new(2026, 5, 31)
      )
      res_rent = described_class.call(charge: rent_charge)
      expect(res_rent).to be_success
      expect(res_rent.value!.data[:journal_entry].description).to eq("Rent - May 2026")

      # Reimbursement without description
      expense = create(:expense, property: property, amount: 300)
      reimb_charge = create(:charge, :reimbursement_charge, tenancy: tenancy, source_expense: expense, description: nil)
      res_reimb = described_class.call(charge: reimb_charge)
      expect(res_reimb).to be_success
      expect(res_reimb.value!.data[:journal_entry].description).to eq("Utility reimbursement")

      # Other without description
      other_charge = create(:charge, :other_charge, tenancy: tenancy, description: nil)
      res_other = described_class.call(charge: other_charge)
      expect(res_other).to be_success
      expect(res_other.value!.data[:journal_entry].description).to eq("Tenant charge")
    end
  end
end
