require "rails_helper"

RSpec.describe GenerateDueRentChargesJob, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:property) { create(:property, entity: user.default_entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let!(:tenancy) do
    create(:tenancy,
      rentable_unit: unit,
      commencement_date: Date.new(2026, 1, 1),
      termination_date: Date.new(2026, 12, 31)
    )
  end
  let!(:rent_term) do
    create(:rent_term,
      tenancy: tenancy,
      amount_cents: 150_000,
      due_day: 1,
      frequency: "monthly",
      effective_from: Date.new(2026, 1, 1),
      effective_until: Date.new(2026, 12, 31)
    )
  end

  describe "#perform" do
    it "calls RentCharges::GenerateThroughService for active tenancies" do
      expect {
        described_class.new.perform(Date.new(2026, 2, 15))
      }.to change(Charge, :count).by(2) # Jan and Feb charges
    end

    it "defaults through_date to Date.current when as_of is nil" do
      expect {
        described_class.new.perform
      }.to change(Charge, :count)
    end

    it "raises GenerationError when generation fails for any tenancy" do
      allow(RentCharges::GenerateThroughService).to receive(:call).and_return(
        ServiceResult.failure(error: "Account not found", code: :missing_account)
      )

      expect {
        described_class.new.perform(Date.new(2026, 2, 15))
      }.to raise_error(GenerateDueRentChargesJob::GenerationError, /Account not found/)
    end

    it "evaluates Date.current in each entity's timezone when as_of is nil and skips orphaned entities" do
      pacific_user = create(:user)
      pacific_user.default_entity.update!(timezone: "America/Los_Angeles")
      pacific_property = create(:property, entity: pacific_user.default_entity)
      pacific_unit = create(:rentable_unit, property: pacific_property)
      pacific_tenancy = create(:tenancy,
        rentable_unit: pacific_unit,
        commencement_date: Date.new(2026, 1, 1),
        termination_date: Date.new(2026, 12, 31)
      )
      create(:rent_term,
        tenancy: pacific_tenancy,
        amount_cents: 150_000,
        due_day: 1,
        frequency: "monthly",
        effective_from: Date.new(2026, 1, 1),
        effective_until: Date.new(2026, 12, 31)
      )

      orphaned_entity = create(:entity, name: "Orphaned Co")
      orphaned_prop = create(:property, entity: orphaned_entity)
      orphaned_unit = create(:rentable_unit, property: orphaned_prop)
      orphaned_tenancy = create(:tenancy,
        rentable_unit: orphaned_unit,
        commencement_date: Date.new(2026, 1, 1),
        termination_date: Date.new(2026, 12, 31)
      )
      create(:rent_term,
        tenancy: orphaned_tenancy,
        amount_cents: 100_000,
        due_day: 1,
        frequency: "monthly",
        effective_from: Date.new(2026, 1, 1),
        effective_until: Date.new(2026, 12, 31)
      )

      # 2026-02-01 01:00 UTC is already Feb 1 in UTC, but still Jan 31 17:00 in America/Los_Angeles.
      travel_to Time.utc(2026, 2, 1, 1, 0, 0) do
        described_class.new.perform
      end

      expect(tenancy.charges.where(charge_kind: "rent").pluck(:service_period_start)).to contain_exactly(
        Date.new(2026, 1, 1),
        Date.new(2026, 2, 1)
      )
      expect(pacific_tenancy.charges.where(charge_kind: "rent").pluck(:service_period_start)).to contain_exactly(
        Date.new(2026, 1, 1)
      )
      expect(orphaned_tenancy.charges).to be_empty
    end
  end
end
