require "rails_helper"

RSpec.describe TenantPortal::ParticipationPeriods do
  let(:termination_date) { nil }
  let(:tenancy) { create(:tenancy, agreement_type: "month_to_month", commencement_date: Date.new(2026, 1, 1), termination_date: termination_date) }
  let(:party) { create(:party, entity: tenancy.accounting_entity) }

  def participate(from, through, role: "tenant", as: party)
    create(:tenancy_party, tenancy: tenancy, party: as, role: role, effective_from: from, effective_until: through)
  end

  def periods
    described_class.new(tenancy: tenancy.reload, party_ids: [ party.id ])
  end

  def clamp(from, through)
    periods.clamp(Accounting::DateRange.new(from: from, through: through))&.then { |range| [ range.from, range.through ] }
  end

  it "ends with a tenant who leaves while the tenancy continues" do
    participate(Date.new(2026, 1, 1), Date.new(2026, 6, 30))

    expect(periods.cover?(Date.new(2026, 6, 30))).to be(true)
    expect(periods.cover?(Date.new(2026, 7, 1))).to be(false)
    expect(periods.latest_on_or_before(Date.new(2026, 11, 15))).to eq(Date.new(2026, 6, 30))
    expect(clamp(nil, Date.new(2026, 11, 15))).to eq([ nil, Date.new(2026, 6, 30) ])
    expect(clamp(Date.new(2026, 7, 1), Date.new(2026, 11, 15))).to be_nil
  end

  it "begins with a tenant who joins partway through" do
    participate(Date.new(2026, 7, 1), nil)

    expect(periods.cover?(Date.new(2026, 6, 30))).to be(false)
    expect(periods.latest_on_or_before(Date.new(2026, 6, 30))).to be_nil
    expect(clamp(nil, Date.new(2026, 11, 15))).to eq([ Date.new(2026, 7, 1), Date.new(2026, 11, 15) ])
    expect(clamp(Date.new(2026, 1, 1), Date.new(2026, 6, 30))).to be_nil
  end

  it "leaves out the gap between two periods" do
    participate(Date.new(2026, 1, 1), Date.new(2026, 3, 31))
    participate(Date.new(2026, 8, 1), nil)

    expect(periods.cover?(Date.new(2026, 5, 1))).to be(false)
    expect(clamp(Date.new(2026, 5, 1), Date.new(2026, 9, 30))).to eq([ Date.new(2026, 8, 1), Date.new(2026, 9, 30) ])
    expect(clamp(Date.new(2026, 2, 1), Date.new(2026, 5, 31))).to eq([ Date.new(2026, 2, 1), Date.new(2026, 3, 31) ])
    expect(clamp(Date.new(2026, 5, 1), Date.new(2026, 5, 31))).to be_nil
  end

  it "ignores other parties and other roles" do
    participate(Date.new(2026, 1, 1), nil, role: "guarantor")
    participate(Date.new(2026, 1, 1), nil, as: create(:party, entity: tenancy.accounting_entity))

    expect(periods.cover?(Date.new(2026, 2, 1))).to be(false)
  end

  context "when the tenancy has ended" do
    let(:termination_date) { Date.new(2026, 9, 30) }

    it "keeps deposits before move-in and settlement after move-out for tenants there throughout" do
      participate(Date.new(2026, 1, 1), Date.new(2026, 9, 30))

      expect(periods.cover?(Date.new(2025, 12, 15))).to be(true)
      expect(periods.cover?(Date.new(2026, 10, 20))).to be(true)
    end
  end
end
