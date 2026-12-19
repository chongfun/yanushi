require "rails_helper"

RSpec.describe ApplicationHelper, type: :helper do
  describe "#activity_source_path" do
    let(:user) { create(:user) }
    let(:tenancy) { create(:tenancy, rentable_unit: create(:rentable_unit, property: create(:property, entity: user.default_entity))) }
    let(:charge) do
      Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1)
      ).value!.data[:charge]
    end

    before { Accounting::ChartOfAccounts.ensure_for(user.default_entity) }

    def row_for(entry)
      Accounting::ActivityProjector.project(entry)
    end

    it "links a charge row to the charge" do
      entry = charge.journal_entries.find_by!(event_type: "charge_posted")
      expect(helper.activity_source_path(row_for(entry))).to eq(charge_path(charge))
    end

    it "links a forgiveness row to the charge it forgave" do
      entry = ChargeWaivers::CreateService.call(charge: charge, amount_cents: 500, occurred_on: Date.new(2026, 11, 2)).value!.data[:journal_entry]
      expect(helper.activity_source_path(row_for(entry))).to eq(charge_path(charge))
    end

    it "links a security deposit row to the tenancy's deposit page" do
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 10_000)
      row = row_for(charge.journal_entries.first).with(source: deposit)
      expect(helper.activity_source_path(row)).to eq(tenancy_security_deposit_path(tenancy))
    end

    it "falls back to the journal entry" do
      entry = charge.journal_entries.first
      row = row_for(entry).with(source: nil)
      expect(helper.activity_source_path(row)).to eq(journal_entry_path(entry))
    end
  end
end
