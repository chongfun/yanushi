require "rails_helper"

RSpec.describe Accounting::ClosePeriodService do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }

  it "closes an open period, updates books_closed_through, and records an audit event" do
    expect {
      result = described_class.call(
        entity: entity,
        closed_through: "2025-12-31",
        performed_by: user,
        reason: "Filed 2025 Schedule E"
      )
      expect(result).to be_success
      expect(result.value!.data[:entity].books_closed_through).to eq(Date.new(2025, 12, 31))
      event = result.value!.data[:event]
      expect(event.action).to eq("close")
      expect(event.previous_closed_through).to be_nil
      expect(event.closed_through).to eq(Date.new(2025, 12, 31))
      expect(event.reason).to eq("Filed 2025 Schedule E")
      expect(event.performed_by).to eq(user)
    }.to change(AccountingPeriodEvent, :count).by(1)
  end

  it "rejects invalid or blank dates" do
    res = described_class.call(entity: entity, closed_through: "not-a-date", performed_by: user)
    expect(res).to be_failure
    expect(res.failure.code).to eq(:invalid_input)
  end

  it "rejects a close date on or before the existing books_closed_through date" do
    entity.update!(books_closed_through: Date.new(2025, 12, 31))

    res = described_class.call(entity: entity, closed_through: Date.new(2025, 12, 31), performed_by: user)
    expect(res).to be_failure
    expect(res.failure.code).to eq(:invalid_date)
    expect(entity.reload.books_closed_through).to eq(Date.new(2025, 12, 31))
  end

  it "accepts Time objects responding to to_date" do
    res = described_class.call(entity: entity, closed_through: Time.utc(2025, 12, 31, 15, 0), performed_by: user)
    expect(res).to be_success
    expect(entity.reload.books_closed_through).to eq(Date.new(2025, 12, 31))
  end

  it "leaves the books open when the entity can't be saved" do
    entity.update_columns(name: "")

    expect {
      res = described_class.call(entity: entity, closed_through: Date.new(2025, 12, 31), performed_by: user)
      expect(res).to be_failure
      expect(res.failure.code).to eq(:validation_error)
      expect(res.failure.error).to eq("Entity name can't be blank")
    }.not_to change(AccountingPeriodEvent, :count)
    expect(entity.reload.books_closed_through).to be_nil
  end
end
