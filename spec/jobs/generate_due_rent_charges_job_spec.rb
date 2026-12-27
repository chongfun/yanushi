require "rails_helper"
require "active_job/continuation/test_helper"

RSpec.describe GenerateDueRentChargesJob, type: :job do
  include ActiveSupport::Testing::TimeHelpers
  include ActiveJob::Continuation::TestHelper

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

  before do
    clear_enqueued_jobs
    clear_performed_jobs
  end

  after do
    clear_enqueued_jobs
    clear_performed_jobs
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

  describe "continuations" do
    it "raises GenerationError from perform_now without swallowing or re-enqueuing" do
      allow(RentCharges::GenerateThroughService).to receive(:call).and_return(
        ServiceResult.failure(error: "Account not found", code: :missing_account)
      )

      expect {
        described_class.perform_now(Date.new(2026, 2, 15))
      }.to raise_error(GenerateDueRentChargesJob::GenerationError, /Account not found/)

      expect(enqueued_jobs).to be_empty
    end

    it "interrupts and resumes in as_of mode without reprocessing completed tenancies" do
      unit_2 = create(:rentable_unit, property: property)
      tenancy_2 = create(:tenancy,
        rentable_unit: unit_2,
        commencement_date: Date.new(2026, 1, 1),
        termination_date: Date.new(2026, 12, 31)
      )
      create(:rent_term,
        tenancy: tenancy_2,
        amount_cents: 150_000,
        due_day: 1,
        frequency: "monthly",
        effective_from: Date.new(2026, 1, 1),
        effective_until: Date.new(2026, 12, 31)
      )

      processed_ids = []
      allow(RentCharges::GenerateThroughService).to receive(:call).and_wrap_original do |original, **kwargs|
        processed_ids << kwargs[:tenancy].id
        original.call(**kwargs)
      end

      described_class.perform_later(Date.new(2026, 2, 15))

      interrupt_job_during_step(described_class, :generate_for_date, cursor: tenancy.id + 1) do
        perform_enqueued_jobs
      end

      expect(processed_ids).to eq([ tenancy.id ])
      expect(tenancy.charges.count).to eq(2)
      expect(tenancy_2.charges.count).to eq(0)
      expect(enqueued_jobs.size).to eq(1)
      expect(enqueued_jobs.first["continuation"]["current"]).to eq([ "generate_for_date", tenancy.id + 1 ])

      perform_enqueued_jobs

      expect(processed_ids).to eq([ tenancy.id, tenancy_2.id ])
      expect(tenancy_2.charges.count).to eq(2)
      expect(enqueued_jobs).to be_empty
    end

    it "interrupts and resumes in entity-timezone mode without reprocessing completed tenancies" do
      unit_2 = create(:rentable_unit, property: property)
      tenancy_2 = create(:tenancy,
        rentable_unit: unit_2,
        commencement_date: Date.new(2026, 1, 1),
        termination_date: Date.new(2026, 12, 31)
      )
      create(:rent_term,
        tenancy: tenancy_2,
        amount_cents: 150_000,
        due_day: 1,
        frequency: "monthly",
        effective_from: Date.new(2026, 1, 1),
        effective_until: Date.new(2026, 12, 31)
      )

      other_user = create(:user)
      other_property = create(:property, entity: other_user.default_entity)
      other_unit = create(:rentable_unit, property: other_property)
      tenancy_3 = create(:tenancy,
        rentable_unit: other_unit,
        commencement_date: Date.new(2026, 1, 1),
        termination_date: Date.new(2026, 12, 31)
      )
      create(:rent_term,
        tenancy: tenancy_3,
        amount_cents: 150_000,
        due_day: 1,
        frequency: "monthly",
        effective_from: Date.new(2026, 1, 1),
        effective_until: Date.new(2026, 12, 31)
      )

      processed_ids = []
      allow(RentCharges::GenerateThroughService).to receive(:call).and_wrap_original do |original, **kwargs|
        processed_ids << kwargs[:tenancy].id
        original.call(**kwargs)
      end

      travel_to Time.utc(2026, 2, 15, 12, 0, 0) do
        described_class.perform_later

        interrupt_job_during_step(described_class, :generate_for_entities, cursor: [ user.default_entity.id, tenancy.id + 1 ]) do
          perform_enqueued_jobs
        end

        expect(processed_ids).to eq([ tenancy.id ])
        expect(tenancy_2.charges.count).to eq(0)
        expect(tenancy_3.charges.count).to eq(0)
        expect(enqueued_jobs.size).to eq(1)

        perform_enqueued_jobs

        expect(processed_ids).to eq([ tenancy.id, tenancy_2.id, tenancy_3.id ])
        expect(tenancy_2.charges.count).to eq(2)
        expect(tenancy_3.charges.count).to eq(2)
        expect(enqueued_jobs).to be_empty
      end
    end

    it "resumes cleanly from tenancy id 0 when the previously active entity is excluded from scope" do
      entity_1 = user.default_entity
      other_user = create(:user)
      entity_2 = other_user.default_entity
      other_property = create(:property, entity: entity_2)
      other_unit = create(:rentable_unit, property: other_property)
      tenancy_2 = create(:tenancy,
        rentable_unit: other_unit,
        commencement_date: Date.new(2026, 1, 1),
        termination_date: Date.new(2026, 12, 31)
      )
      create(:rent_term,
        tenancy: tenancy_2,
        amount_cents: 150_000,
        due_day: 1,
        frequency: "monthly",
        effective_from: Date.new(2026, 1, 1),
        effective_until: Date.new(2026, 12, 31)
      )

      unit_1b = create(:rentable_unit, property: property)
      tenancy_1b = create(:tenancy,
        rentable_unit: unit_1b,
        commencement_date: Date.new(2026, 1, 1),
        termination_date: Date.new(2026, 12, 31)
      )
      create(:rent_term,
        tenancy: tenancy_1b,
        amount_cents: 150_000,
        due_day: 1,
        frequency: "monthly",
        effective_from: Date.new(2026, 1, 1),
        effective_until: Date.new(2026, 12, 31)
      )

      expect(entity_1.id).to be < entity_2.id
      expect(tenancy_2.id).to be < tenancy_1b.id

      travel_to Time.utc(2026, 2, 15, 12, 0, 0) do
        described_class.perform_later

        interrupt_job_during_step(described_class, :generate_for_entities, cursor: [ entity_1.id, tenancy_1b.id + 1 ]) do
          perform_enqueued_jobs
        end

        expect(tenancy_2.charges.count).to eq(0)

        entity_1.memberships.delete_all

        perform_enqueued_jobs

        expect(tenancy_2.charges.count).to eq(2)
        expect(enqueued_jobs).to be_empty
      end
    end

    it "preserves failures recorded before interruption and raises GenerationError after resume" do
      unit_2 = create(:rentable_unit, property: property)
      tenancy_2 = create(:tenancy,
        rentable_unit: unit_2,
        commencement_date: Date.new(2026, 1, 1),
        termination_date: Date.new(2026, 12, 31)
      )
      create(:rent_term,
        tenancy: tenancy_2,
        amount_cents: 150_000,
        due_day: 1,
        frequency: "monthly",
        effective_from: Date.new(2026, 1, 1),
        effective_until: Date.new(2026, 12, 31)
      )

      allow(RentCharges::GenerateThroughService).to receive(:call).and_wrap_original do |original, **kwargs|
        if kwargs[:tenancy].id == tenancy.id
          ServiceResult.failure(error: "Account not found", code: :missing_account)
        else
          original.call(**kwargs)
        end
      end

      described_class.perform_later(Date.new(2026, 2, 15))

      expect {
        interrupt_job_during_step(described_class, :generate_for_date, cursor: tenancy.id + 1) do
          perform_enqueued_jobs
        end
      }.not_to raise_error

      expect(enqueued_jobs.size).to eq(1)
      expect(enqueued_jobs.first["failures"]).to include(/Tenancy ##{tenancy.id}: \[missing_account\] Account not found/)

      expect {
        perform_enqueued_jobs
      }.to raise_error(GenerateDueRentChargesJob::GenerationError, /Account not found/)

      expect(tenancy_2.charges.count).to eq(2)
      expect(enqueued_jobs).to be_empty
    end
  end
end
