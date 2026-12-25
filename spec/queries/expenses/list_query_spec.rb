require "rails_helper"

RSpec.describe Expenses::ListQuery do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:other_property) { create(:property, entity: entity) }

  def list(**filters)
    described_class.call(entity: entity, **filters)
  end

  def record(property:, expense_kind:, amount_cents:, **attributes)
    create(:expense, :posted, property: property, expense_kind: expense_kind, amount_cents: amount_cents, **attributes)
  end

  def record_split(*lines)
    Expenses::CreateService.call(
      entity: entity,
      payment_account: entity.default_operating_account,
      paid_on: Date.current,
      lines: lines.map { |line_property, kind, amount| { property: line_property, line_kind: kind, amount: amount } }
    ).value!.data[:expense]
  end

  # The model gives every new expense a line, so only rows from before lines
  # existed have none.
  def record_without_lines(**attributes)
    record(**attributes).tap { |expense| ExpenseLine.where(expense_id: expense.id).delete_all }
  end

  it "lists the entity's expenses, newest first" do
    create(:expense, :posted)
    older = record(property: property, expense_kind: "repairs", amount_cents: 100, paid_on: Date.new(2026, 1, 1))
    newer = record(property: property, expense_kind: "repairs", amount_cents: 100, paid_on: Date.new(2026, 1, 2))
    newer_that_day = record(property: property, expense_kind: "repairs", amount_cents: 100, paid_on: newer.paid_on,
                            created_at: newer.created_at + 1.minute)

    expect(list.expenses.to_a).to eq([ newer_that_day, newer, older ])
  end

  it "keeps the expenses inside the dates, both ends included" do
    record(property: property, expense_kind: "repairs", amount_cents: 100, paid_on: Date.new(2024, 12, 31))
    first = record(property: property, expense_kind: "repairs", amount_cents: 200, paid_on: Date.new(2025, 1, 1))
    last = record(property: property, expense_kind: "repairs", amount_cents: 300, paid_on: Date.new(2025, 12, 31))

    result = list(date_range: Accounting::DateRange.new(year: 2025))
    expect(result.expenses).to contain_exactly(first, last)
    expect(result.paid_total_cents).to eq(500)
  end

  it "searches the vendor, the description and the reference, with wildcards as literals" do
    by_vendor = record(property: property, expense_kind: "repairs", amount_cents: 100, vendor_name: "Acme 100%", description: "x", external_reference: "x")
    by_description = record(property: property, expense_kind: "repairs", amount_cents: 100, vendor_name: "x", description: "Paid acme", external_reference: "x")
    by_reference = record(property: property, expense_kind: "repairs", amount_cents: 100, vendor_name: "x", description: "x", external_reference: "ACME-7")
    record(property: property, expense_kind: "repairs", amount_cents: 100, vendor_name: "x", description: "x", external_reference: "x")

    expect(list(search: "acme").expenses).to contain_exactly(by_vendor, by_description, by_reference)
    expect(list(search: "%").expenses).to contain_exactly(by_vendor)
  end

  it "leaves voided expenses out of the paid total and unposted ones out of both" do
    record(property: property, expense_kind: "repairs", amount_cents: 100)
    create(:expense, :voided, property: property, amount_cents: 20)
    create(:expense, property: property, amount_cents: 3)

    expect(list).to have_attributes(paid_total_cents: 100, voided_total_cents: 20)
    expect(list(property_id: property.id)).to have_attributes(paid_total_cents: 100, voided_total_cents: 20)
  end

  describe "split expenses" do
    let!(:shared) { record_split([ property, "insurance", "600.00" ], [ other_property, "insurance", "400.00" ]) }
    let!(:mixed) { record_split([ property, "mortgage_interest", "1200.00" ], [ other_property, "taxes", "300.00" ]) }

    it "counts the whole expense when neither property nor category is given" do
      expect(list.paid_total_cents).to eq(250_000)
    end

    it "lists a split when one line matches, but counts only the matching lines" do
      expect(list(property_id: other_property.id)).to have_attributes(
        expenses: contain_exactly(shared, mixed), paid_total_cents: 70_000
      )
      expect(list(expense_kind: "insurance")).to have_attributes(
        expenses: contain_exactly(shared), paid_total_cents: 100_000
      )
    end

    it "needs the property and the category on the same line" do
      expect(list(property_id: property.id, expense_kind: "mortgage_interest")).to have_attributes(
        expenses: contain_exactly(mixed), paid_total_cents: 120_000
      )
      expect(list(property_id: other_property.id, expense_kind: "mortgage_interest")).to have_attributes(
        expenses: be_empty, paid_total_cents: 0
      )
    end

    it "counts only the matching lines of a voided split" do
      expect(Expenses::VoidService.call(expense: shared, entity: entity)).to be_success

      expect(list(property_id: other_property.id)).to have_attributes(paid_total_cents: 30_000, voided_total_cents: 40_000)
    end

    it "keeps the other filters on a split whose line matches" do
      last_year = Accounting::DateRange.new(year: Date.current.year - 1)

      expect(list(property_id: property.id, date_range: last_year)).to have_attributes(expenses: be_empty, paid_total_cents: 0)
    end
  end

  describe "expenses without lines" do
    let!(:repair) { record_without_lines(property: property, expense_kind: "repairs", amount_cents: 500) }

    before { record_without_lines(property: other_property, expense_kind: "taxes", amount_cents: 70) }

    it "matches and counts them by their own property and category" do
      [ { property_id: property.id }, { expense_kind: "repairs" }, { property_id: property.id, expense_kind: "repairs" } ].each do |filters|
        expect(list(**filters)).to have_attributes(expenses: contain_exactly(repair), paid_total_cents: 500)
      end
      expect(list(property_id: property.id, expense_kind: "taxes")).to have_attributes(expenses: be_empty, paid_total_cents: 0)
    end

    it "adds them to the lines that match" do
      record(property: property, expense_kind: "repairs", amount_cents: 1_000)

      expect(list(property_id: property.id).paid_total_cents).to eq(1_500)
    end
  end
end
