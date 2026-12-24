require "rails_helper"

RSpec.describe Tenancies::UpdateService do
  let(:user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:party) { create(:party, entity: user) }
  let(:tenancy) do
    create(:tenancy,
      rentable_unit: unit,
      agreement_type: "month_to_month",
      commencement_date: Date.new(2025, 1, 1),
      termination_date: nil,
      late_period_days: 5
    )
  end
  let!(:term) do
    create(:rent_term,
      tenancy: tenancy,
      amount_cents: 150_000,
      effective_from: Date.new(2025, 1, 1),
      effective_until: nil
    )
  end
  let!(:tenancy_party) do
    create(:tenancy_party,
      tenancy: tenancy,
      party: party,
      role: "tenant",
      effective_from: Date.new(2025, 1, 1),
      effective_until: nil
    )
  end

  describe ".call" do
    context "with valid update params capping open-ended tenancy" do
      let(:params) do
        {
          late_period_days: 10,
          termination_date: Date.new(2025, 6, 30)
        }
      end

      it "successfully updates tenancy and caps open-ended child records" do
        result = described_class.call(entity: user, tenancy: tenancy, params: params)

        expect(result).to be_success
        expect(tenancy.reload.late_period_days).to eq(10)
        expect(tenancy.termination_date).to eq(Date.new(2025, 6, 30))
        expect(term.reload.effective_until).to eq(Date.new(2025, 6, 30))
        expect(tenancy_party.reload.effective_until).to eq(Date.new(2025, 6, 30))
      end
    end

    context "when extending a fixed-term tenancy" do
      let(:fixed_unit) { create(:rentable_unit, property: property, name: "Fixed Unit") }
      let(:fixed_tenancy) do
        create(:tenancy,
          rentable_unit: fixed_unit,
          agreement_type: "fixed_term",
          commencement_date: Date.new(2025, 1, 1),
          termination_date: Date.new(2025, 12, 31)
        )
      end
      let!(:active_term) do
        create(:rent_term,
          tenancy: fixed_tenancy,
          amount_cents: 200_000,
          effective_from: Date.new(2025, 1, 1),
          effective_until: Date.new(2025, 12, 31)
        )
      end
      let!(:active_party) do
        create(:tenancy_party,
          tenancy: fixed_tenancy,
          party: party,
          role: "tenant",
          effective_from: Date.new(2025, 1, 1),
          effective_until: Date.new(2025, 12, 31)
        )
      end
      let!(:past_party) do
        create(:tenancy_party,
          tenancy: fixed_tenancy,
          party: create(:party, entity: user, display_name: "Past Occupant"),
          role: "occupant",
          effective_from: Date.new(2025, 1, 1),
          effective_until: Date.new(2025, 6, 30)
        )
      end

      it "auto-extends child records ending at old termination date to new termination date" do
        result = described_class.call(
          entity: user,
          tenancy: fixed_tenancy,
          params: { termination_date: Date.new(2026, 3, 31) }
        )

        expect(result).to be_success
        expect(fixed_tenancy.reload.termination_date).to eq(Date.new(2026, 3, 31))
        expect(active_term.reload.effective_until).to eq(Date.new(2026, 3, 31))
        expect(active_party.reload.effective_until).to eq(Date.new(2026, 3, 31))
        # Past record ending earlier remains untouched
        expect(past_party.reload.effective_until).to eq(Date.new(2025, 6, 30))
      end

      it "auto-extends child records to nil when converting fixed-term to open-ended" do
        result = described_class.call(
          entity: user,
          tenancy: fixed_tenancy,
          params: { agreement_type: "month_to_month", termination_date: nil }
        )

        expect(result).to be_success
        expect(fixed_tenancy.reload.termination_date).to be_nil
        expect(active_term.reload.effective_until).to be_nil
        expect(active_party.reload.effective_until).to be_nil
        expect(past_party.reload.effective_until).to eq(Date.new(2025, 6, 30))
      end
    end

    context "when new termination date is before a rent term start date" do
      let(:params) do
        {
          termination_date: Date.new(2024, 12, 31)
        }
      end

      it "prevents update and returns failure" do
        result = described_class.call(entity: user, tenancy: tenancy, params: params)

        expect(result).to be_failure
        expect(result.failure.error).to include("Cannot set termination date before the start of existing rent term")
      end
    end

    context "when new termination date is before a participant start date" do
      before do
        term.update!(effective_from: Date.new(2025, 1, 1))
        tenancy_party.update!(effective_from: Date.new(2025, 4, 1))
      end

      let(:params) do
        {
          termination_date: Date.new(2025, 3, 31)
        }
      end

      it "prevents update and returns failure" do
        result = described_class.call(entity: user, tenancy: tenancy, params: params)

        expect(result).to be_failure
        expect(result.failure.error).to include("Cannot set termination date before existing participant start date")
      end

      it "returns validation error when termination_date is a malformed string" do
        params = { termination_date: "not-a-date" }
        result = described_class.call(entity: user, tenancy: tenancy, params: params)

        expect(result).to be_failure
        expect(result.failure.code).to eq(:validation_error)
        expect(result.failure.error).to include("Termination date is invalid")
      end
    end

    context "when new termination date is before live rent charges end date" do
      before do
        create(:charge, :rent_charge, :posted,
          tenancy: tenancy,
          rent_term: term,
          amount_cents: 150_000,
          charge_date: Date.new(2025, 8, 1),
          due_on: Date.new(2025, 8, 1),
          service_period_start: Date.new(2025, 8, 1),
          service_period_end: Date.new(2025, 8, 31)
        )
      end

      it "rejects shortening termination date if live rent charge exceeds new date" do
        result = described_class.call(
          tenancy: tenancy,
          params: { termination_date: Date.new(2025, 7, 31) }
        )

        expect(result).to be_failure
        expect(result.failure.code).to eq(:conflict)
        expect(result.failure.error).to include("Cannot set termination date before existing rent charges end date")
      end
    end

    it "fails when continuous tenant coverage is broken during update" do
      allow(tenancy).to receive(:continuous_tenant_coverage?).and_return(false)
      result = described_class.call(
        tenancy: tenancy,
        params: { late_period_days: 15 }
      )
      expect(result).to be_failure
      expect(result.failure.code).to eq(:validation_error)
      expect(result.failure.error).to include("continuous tenant coverage")
    end

    it "refuses to extend past a final month that was already billed as prorated rent" do
      short_unit = create(:rentable_unit, property: property)
      short = create(:tenancy,
        rentable_unit: short_unit,
        agreement_type: "fixed_term",
        commencement_date: Date.new(2026, 1, 1),
        termination_date: Date.new(2026, 4, 15)
      )
      create(:rent_term,
        tenancy: short,
        amount_cents: 300_000,
        proration_method: "actual_days",
        effective_from: Date.new(2026, 1, 1),
        effective_until: Date.new(2026, 4, 15)
      )
      create(:tenancy_party, tenancy: short, party: party, role: "tenant", effective_from: Date.new(2026, 1, 1), effective_until: Date.new(2026, 4, 15))
      expect(RentCharges::GenerateThroughService.call(tenancy: short, through: Date.new(2026, 4, 30))).to be_success
      expect(short.charges.rent.find_by!(service_period_end: Date.new(2026, 4, 15)).amount_cents).to eq(150_000)

      result = described_class.call(entity: user, tenancy: short, params: { termination_date: Date.new(2026, 4, 30) })

      expect(result).to be_failure
      expect(result.failure.code).to eq(:conflict)
      expect(result.failure.error).to include("Void that charge first")
      expect(short.reload.termination_date).to eq(Date.new(2026, 4, 15))
    end


    it "shortens only the records that run past the new end date" do
      unit2 = create(:rentable_unit, property: property, name: "Unit 2")
      fixed = create(:tenancy, rentable_unit: unit2, agreement_type: "fixed_term", commencement_date: Date.new(2025, 1, 1), termination_date: Date.new(2025, 12, 15))
      first_term = create(:rent_term, tenancy: fixed, amount_cents: 150_000, effective_from: Date.new(2025, 1, 1), effective_until: Date.new(2025, 3, 31))
      last_term = create(:rent_term, tenancy: fixed, amount_cents: 160_000, effective_from: Date.new(2025, 4, 1), effective_until: Date.new(2025, 12, 15))
      stays = create(:tenancy_party, tenancy: fixed, party: party, role: "tenant", effective_from: Date.new(2025, 1, 1), effective_until: Date.new(2025, 12, 15))
      left_early = create(:tenancy_party, tenancy: fixed, party: create(:party, entity: user), role: "tenant", effective_from: Date.new(2025, 1, 1), effective_until: Date.new(2025, 2, 28))

      result = described_class.call(entity: user, tenancy: fixed, params: { termination_date: Date.new(2025, 9, 30) })

      expect(result).to be_success
      expect([ first_term, last_term, left_early, stays ].map { |record| record.reload.effective_until }).to eq(
        [ Date.new(2025, 3, 31), Date.new(2025, 9, 30), Date.new(2025, 2, 28), Date.new(2025, 9, 30) ]
      )
    end

    it "leaves an open-ended tenancy open when the end date is sent blank" do
      result = described_class.call(entity: user, tenancy: tenancy, params: { termination_date: "", late_period_days: 7 })

      expect(result).to be_success
      expect(tenancy.reload).to have_attributes(termination_date: nil, late_period_days: 7)
      expect([ term, tenancy_party ].map { |record| record.reload.effective_until }).to eq([ nil, nil ])
    end
  end
end
