require "rails_helper"

RSpec.describe Accounting::ReopenPeriodService do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }

  before do
    entity.update!(books_closed_through: Date.new(2025, 12, 31))
  end

  it "reopens all periods when closed_through is omitted and records an audit event" do
    expect {
      res = described_class.call(entity: entity, performed_by: user, reason: "Amending 2025 return")
      expect(res).to be_success
      expect(entity.reload.books_closed_through).to be_nil
      event = res.value!.data[:event]
      expect(event.action).to eq("reopen")
      expect(event.previous_closed_through).to eq(Date.new(2025, 12, 31))
      expect(event.closed_through).to be_nil
      expect(event.reason).to eq("Amending 2025 return")
    }.to change(AccountingPeriodEvent, :count).by(1)
  end

  it "reopens partially to an earlier closed_through date" do
    res = described_class.call(
      entity: entity,
      closed_through: "2024-12-31",
      performed_by: user,
      reason: "Reopen 2025 only"
    )
    expect(res).to be_success
    expect(entity.reload.books_closed_through).to eq(Date.new(2024, 12, 31))
  end

  it "requires a reason" do
    res = described_class.call(entity: entity, performed_by: user, reason: "   ")
    expect(res).to be_failure
    expect(res.failure.code).to eq(:invalid_input)
    expect(entity.reload.books_closed_through).to eq(Date.new(2025, 12, 31))
  end

  it "rejects reopening when no period is closed" do
    entity.update!(books_closed_through: nil)

    res = described_class.call(entity: entity, performed_by: user, reason: "Any reason")
    expect(res).to be_failure
    expect(res.failure.code).to eq(:not_closed)
  end

  it "rejects invalid or non-earlier closed_through dates" do
    bad_format = described_class.call(entity: entity, closed_through: "bad", performed_by: user, reason: "Fix")
    expect(bad_format).to be_failure
    expect(bad_format.failure.code).to eq(:invalid_input)

    later = described_class.call(entity: entity, closed_through: "2026-01-01", performed_by: user, reason: "Fix")
    expect(later).to be_failure
    expect(later.failure.code).to eq(:invalid_date)
  end

  it "accepts Time objects for closed_through and preserves reason normalization" do
    res = described_class.call(entity: entity, closed_through: Time.utc(2024, 12, 31, 12, 0), performed_by: user, reason: "Amend")
    expect(res).to be_success
    expect(entity.reload.books_closed_through).to eq(Date.new(2024, 12, 31))
  end

  it "keeps the books closed when the entity can't be saved" do
    entity.update_columns(name: "")

    expect {
      res = described_class.call(entity: entity, performed_by: user, reason: "Amend")
      expect(res).to be_failure
      expect(res.failure.code).to eq(:validation_error)
      expect(res.failure.error).to eq("Entity name can't be blank")
    }.not_to change(AccountingPeriodEvent, :count)
    expect(entity.reload.books_closed_through).to eq(Date.new(2025, 12, 31))
  end
end
