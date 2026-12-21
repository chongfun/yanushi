require "rails_helper"

RSpec.describe ChargeWaiver do
  let(:user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:charge) do
    Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "other",
      amount_cents: 10_000,
      charge_date: Date.new(2026, 11, 1)
    ).value!.data[:charge]
  end

  before { Accounting::ChartOfAccounts.ensure_for(user) }

  def build_waiver(**attrs)
    described_class.new({ charge: charge, amount_cents: 500, occurred_on: Date.new(2026, 11, 5) }.merge(attrs))
  end

  def posted_waiver
    ChargeWaivers::CreateService.call(charge: charge, amount: "5.00", occurred_on: Date.new(2026, 11, 5)).value!.data[:waiver]
  end

  it "is valid with an amount and a date on or after the charge date" do
    expect(build_waiver).to be_valid
    expect(build_waiver(occurred_on: Date.new(2026, 11, 1))).to be_valid
  end

  it "requires a positive whole number of cents" do
    expect(build_waiver(amount_cents: 0)).not_to be_valid
    expect(build_waiver(amount_cents: -5)).not_to be_valid
    expect(build_waiver(amount_cents: nil)).not_to be_valid
  end

  def date_errors(occurred_on)
    build_waiver(occurred_on: occurred_on).tap(&:valid?).errors[:occurred_on]
  end

  it "requires a date that is neither in the future nor before the charge" do
    expect(date_errors(nil)).to include("can't be blank")
    expect(date_errors(Date.current + 1)).to include("cannot be in the future")
    expect(date_errors(Date.new(2026, 10, 31))).to include("cannot precede the charge being forgiven (2026-11-01)")
  end

  it "keeps posting and voiding in the services" do
    expect(build_waiver(posted_at: Time.current)).not_to be_valid
    expect(build_waiver(voided_at: Time.current)).not_to be_valid

    waiver = posted_waiver
    expect(waiver.update(voided_at: Time.current)).to be(false)
    expect(waiver.errors[:voided_at].first).to include("ChargeWaivers::VoidService")
    waiver.reload
    expect(waiver.update(posted_at: 1.day.ago)).to be(false)
  end

  it_behaves_like "a ledger postable record", service_namespace: "ChargeWaivers", correctable: false do
    def build_draft(**attrs)
      build_waiver(**attrs)
    end

    def immutable_update_attributes
      { amount_cents: 400 }
    end
  end

  it "cannot be changed once posted" do
    waiver = posted_waiver

    expect(waiver.update(amount_cents: 400)).to be(false)
    expect(waiver.errors[:amount_cents]).to include("cannot be modified after forgiveness is posted")
    expect(waiver.reload.update(memo: "edited")).to be(false)
  end

  it "can only be deleted before it is posted" do
    draft = build_waiver.tap(&:save!)
    expect(draft.destroy).to be_truthy

    waiver = posted_waiver
    expect(waiver.destroy).to be(false)
    expect(waiver.errors[:base]).to include("Posted forgiveness cannot be deleted. Void it instead.")
  end

  it "reaches its tenancy and accounting user through the charge" do
    waiver = build_waiver
    expect(waiver.tenancy).to eq(tenancy)
    expect(waiver.accounting_entity).to eq(user)
    expect(described_class.new.accounting_entity).to be_nil
  end

  it "is active only while posted and not voided" do
    draft = build_waiver.tap(&:save!)
    expect(draft).not_to be_active
    expect(described_class.active).not_to include(draft)
    expect(charge.reload.waived_cents).to eq(0)
    expect(Charges::VoidService.call(charge: charge)).to be_success

    fresh_charge = Charges::CreateService.call(
      tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1)
    ).value!.data[:charge]
    waiver = ChargeWaivers::CreateService.call(charge: fresh_charge, amount: "5.00", occurred_on: Date.new(2026, 11, 5)).value!.data[:waiver]
    expect(waiver).to be_active
    expect(described_class.active).to include(waiver)

    ChargeWaivers::VoidService.call(waiver: waiver)
    expect(waiver.reload).not_to be_active
    expect(described_class.active).not_to include(waiver)
  end

  it "computes waived_cents and deposit_applied_cents accurately whether associations are loaded or not" do
    party = create(:party, entity: user)
    deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 50_000)
    SecurityDepositTransactions::ReceiveService.call(
      security_deposit: deposit, party: party, amount_cents: 50_000, occurred_on: Date.new(2026, 1, 1)
    )
    SecurityDepositTransactions::ApplyService.call(
      security_deposit: deposit, charge: charge, amount_cents: 3_000, occurred_on: Date.new(2026, 11, 2)
    )
    posted_waiver

    expect(charge.deposit_applied_cents).to eq(3_000)
    expect(charge.waived_cents).to eq(500)

    preloaded = Charge.includes(:security_deposit_applications, :waivers).find(charge.id)
    expect(preloaded.security_deposit_applications).to be_loaded
    expect(preloaded.waivers).to be_loaded
    expect(preloaded.deposit_applied_cents).to eq(3_000)
    expect(preloaded.waived_cents).to eq(500)
  end
end
