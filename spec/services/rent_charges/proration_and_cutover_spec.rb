require "rails_helper"

RSpec.describe "Day-0 onboarding cutover and prorated rent (#189)" do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenant) { create(:party, entity: entity) }

  describe "Tenancies::CreateService billing_start_date cutover" do
    it "records historical commencement_date while generating charges only from billing_start_date" do
      old_start = Date.current.beginning_of_month - 6.months
      cutover = Date.current.beginning_of_month

      res = Tenancies::CreateService.call(
        entity: entity,
        tenancy_params: {
          rentable_unit_id: unit.id,
          agreement_type: "month_to_month",
          commencement_date: old_start,
          billing_start_date: cutover,
          late_period_days: 5
        },
        participants: [ { party_id: tenant.id, role: "tenant" } ],
        initial_rent: { amount_cents: 200_000, due_day: 1, frequency: "monthly" }
      )

      expect(res).to be_success
      tenancy = res.value!.data[:tenancy]
      expect(tenancy.commencement_date).to eq(old_start)
      expect(tenancy.billing_start_date).to eq(cutover)
      expect(tenancy.charges.where(charge_kind: "rent").count).to eq(1)
      expect(tenancy.charges.where(charge_kind: "rent").first.service_period_start).to eq(cutover)
    end

    it "rejects billing_start_date before commencement_date or after termination_date" do
      invalid = build(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 2, 1), termination_date: Date.new(2026, 6, 30), billing_start_date: Date.new(2026, 1, 15))
      expect(invalid).not_to be_valid
      expect(invalid.errors[:billing_start_date]).to include("must be on or after commencement date")

      invalid.billing_start_date = Date.new(2026, 7, 5)
      expect(invalid).not_to be_valid
      expect(invalid.errors[:billing_start_date]).to include("must be on or before termination date")
    end
  end

  describe "RentTerm#prorated_amount_cents and RentCharges::GenerateService proration" do
    it "prorates actual_days accurately across 28-day, leap-year 29-day, 30-day, and 31-day months" do
      # February non-leap (28 days), move-in Feb 15 -> 14 days = exact 50%
      t_feb = RentTerm.new(amount_cents: 280_000, proration_method: "actual_days")
      expect(t_feb.prorated_amount_cents(Date.new(2025, 2, 15), Date.new(2025, 2, 28))).to eq(140_000)

      # Leap-year February (29 days), move-in Feb 15 -> 15 / 29 of $2,900 = $1,500
      t_leap = RentTerm.new(amount_cents: 290_000, proration_method: "actual_days")
      expect(t_leap.prorated_amount_cents(Date.new(2024, 2, 15), Date.new(2024, 2, 29))).to eq(150_000)

      # 31-day month with rational rounding (16 / 31 of $3,000 = 154838.709... -> 154_839)
      t_mar = RentTerm.new(amount_cents: 300_000, proration_method: "actual_days")
      expect(t_mar.prorated_amount_cents(Date.new(2026, 3, 16), Date.new(2026, 3, 31))).to eq(154_839)

      # 30-day policy uses divisor 30 and caps at 100%; none policy charges full amount
      t_none = RentTerm.new(amount_cents: 300_000, proration_method: "none")
      expect(t_none.prorated_amount_cents(Date.new(2026, 3, 16), Date.new(2026, 3, 31))).to eq(300_000)

      t_30 = RentTerm.new(amount_cents: 300_000, proration_method: "thirty_day")
      expect(t_30.prorated_amount_cents(Date.new(2026, 3, 16), Date.new(2026, 3, 31))).to eq(160_000)
      expect(t_30.prorated_amount_cents(Date.new(2026, 3, 2), Date.new(2026, 3, 31))).to eq(300_000)
    end

    it "prorates partial move-in month and split mid-month rent changes when proration_method != none" do
      res = Tenancies::CreateService.call(
        entity: entity,
        tenancy_params: {
          rentable_unit_id: unit.id,
          agreement_type: "fixed_term",
          commencement_date: Date.new(2026, 2, 15),
          termination_date: Date.new(2026, 12, 31),
          late_period_days: 0
        },
        participants: [ { party_id: tenant.id, role: "tenant" } ],
        initial_rent: {
          amount_cents: 280_000,
          due_day: 1,
          frequency: "monthly",
          proration_method: "actual_days",
          effective_from: Date.new(2026, 2, 15),
          effective_until: Date.new(2026, 12, 31)
        }
      )

      expect(res).to be_success
      tenancy = res.value!.data[:tenancy]
      feb_charge = tenancy.charges.where(charge_kind: "rent").find_by!(service_period_start: Date.new(2026, 2, 15))
      expect(feb_charge.amount_cents).to eq(140_000)
      expect(feb_charge.description).to include("Prorated Rent")

      # Re-running GenerateService for February is idempotent
      expect {
        expect(RentCharges::GenerateService.call(tenancy: tenancy, service_month: Date.new(2026, 2, 1))).to be_success
      }.not_to change(Charge, :count)

      # Attempting mid-month change on already-billed April 2026 conflicts
      expect(
        RentTerms::ChangeService.call(
          tenancy: tenancy,
          amount_cents: 300_000,
          effective_from: Date.new(2026, 4, 16),
          proration_method: "actual_days"
        ).failure.code
      ).to eq(:conflict)

      # Future tenancy with unbilled 2027 supports mid-month rent change & split April segments
      unit_future = create(:rentable_unit, property: property)
      t_future = Tenancies::CreateService.call(
        entity: entity,
        tenancy_params: {
          rentable_unit_id: unit_future.id,
          agreement_type: "fixed_term",
          commencement_date: Date.new(2027, 2, 15),
          termination_date: Date.new(2027, 12, 31),
          late_period_days: 0
        },
        participants: [ { party_id: tenant.id, role: "tenant" } ],
        initial_rent: {
          amount_cents: 280_000,
          due_day: 1,
          frequency: "monthly",
          proration_method: "actual_days",
          effective_from: Date.new(2027, 2, 15),
          effective_until: Date.new(2027, 12, 31)
        }
      ).value!.data[:tenancy]

      change = RentTerms::ChangeService.call(
        tenancy: t_future,
        amount_cents: 300_000,
        effective_from: Date.new(2027, 4, 16),
        proration_method: "actual_days"
      )
      expect(change).to be_success

      apr = RentCharges::GenerateService.call(tenancy: t_future, service_month: Date.new(2027, 4, 1))
      expect(apr).to be_success
      segments = apr.value!.data[:charges]
      expect(segments.size).to eq(2)
      expect(segments.map(&:amount_cents)).to eq([ 140_000, 150_000 ])

      # Thirty-day proration works via GenerateThroughService too
      unit2 = create(:rentable_unit, property: property)
      t30 = Tenancies::CreateService.call(
        entity: entity,
        tenancy_params: {
          rentable_unit_id: unit2.id,
          agreement_type: "month_to_month",
          commencement_date: Date.new(2026, 3, 16),
          late_period_days: 0
        },
        participants: [ { party_id: tenant.id, role: "tenant" } ],
        initial_rent: {
          amount_cents: 300_000,
          due_day: 1,
          frequency: "monthly",
          proration_method: "thirty_day",
          effective_from: Date.new(2026, 3, 16)
        }
      ).value!.data[:tenancy]
      mar_charge = t30.charges.where(charge_kind: "rent").find_by!(service_period_start: Date.new(2026, 3, 16))
      expect(mar_charge.amount_cents).to eq(160_000)

      # Future billing_start_date generates zero charges immediately
      unit3 = create(:rentable_unit, property: property)
      t_later = Tenancies::CreateService.call(
        entity: entity,
        tenancy_params: {
          rentable_unit_id: unit3.id,
          agreement_type: "month_to_month",
          commencement_date: Date.new(2026, 1, 1),
          billing_start_date: Date.current + 2.months,
          late_period_days: 0
        },
        participants: [ { party_id: tenant.id, role: "tenant" } ],
        initial_rent: { amount_cents: 150_000, due_day: 1, frequency: "monthly" }
      ).value!.data[:tenancy]
      expect(t_later.charges.where(charge_kind: "rent")).to be_empty
    end
  end
end
