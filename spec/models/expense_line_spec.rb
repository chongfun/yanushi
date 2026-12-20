require "rails_helper"

RSpec.describe ExpenseLine, type: :model do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:other_property) { create(:property, entity: entity) }
  let(:other_unit) { create(:rentable_unit, property: other_property) }
  let(:foreign_entity) { create(:entity) }
  let(:foreign_property) { create(:property, entity: foreign_entity) }

  it "validates line_kind, positive amount_cents, unit/property consistency, and entity consistency" do
    expense = create(:expense, property: property, expense_kind: "repairs", amount_cents: 10_000)
    line = expense.expense_lines.first!

    expect(line.label).to eq("Repairs")
    expect(line.deductible_expense?).to be(true)
    expect(line.amount).to eq(BigDecimal("100.00"))
    expect(line.formatted_amount).to eq("100.00")

    line.amount = "45.50"
    expect(line.amount_cents).to eq(4550)
    line.amount = "bad"
    expect(line.amount_cents).to be_nil
    line.amount = ""
    expect(line.amount_cents).to be_nil

    draft_expense = build(:expense, entity: entity, property: property, expense_kind: "repairs", amount_cents: 10_000)
    draft_expense.expense_lines.clear
    bad_line = draft_expense.expense_lines.build(property: property, rentable_unit: other_unit, line_kind: "mortgage_principal", amount_cents: 5000, memo: "   ")
    expect(bad_line.label).to eq("Mortgage Principal")
    expect(bad_line.deductible_expense?).to be(false)
    expect(bad_line.memo).to be_nil
    expect(bad_line).not_to be_valid
    expect(bad_line.errors[:rentable_unit]).to include("must belong to the selected property")

    foreign_line = draft_expense.expense_lines.build(property: foreign_property, line_kind: "escrow_funding", amount_cents: 5000)
    expect(foreign_line.label).to eq("Lender Escrow Funding")
    expect(foreign_line).not_to be_valid
    expect(foreign_line.errors[:property]).to include("must belong to the same entity")
  end

  it "blocks updating or destroying lines once the parent expense is posted" do
    res = Expenses::CreateService.call(
      property: property,
      expense_kind: "repairs",
      amount: "120.00",
      paid_on: Date.current
    )
    expect(res).to be_success
    expense = res.value!.data[:expense]
    line = expense.expense_lines.first!

    line.amount_cents = 9_999
    expect(line).not_to be_valid
    expect(line.errors[:base]).to include("Expense lines cannot be modified after the expense is posted")

    expect { line.destroy }.not_to change(ExpenseLine, :count)
    expect(line.errors[:base]).to include("Expense lines cannot be deleted after the expense is posted")

    added_line = expense.expense_lines.build(property: property, line_kind: "repairs", amount_cents: 500)
    expect { expect(added_line.save).to be(false) }.not_to change(ExpenseLine, :count)
    expect(added_line.errors[:base]).to include("Expense lines cannot be modified after the expense is posted")

    draft_expense = create(:expense, property: property, expense_kind: "repairs", amount_cents: 10_000, posted_at: nil)
    line.reload
    expect(line.update(expense: draft_expense)).to be(false)
    expect(line.errors[:base]).to include("Expense lines cannot be modified after the expense is posted")
    expect(line.reload.expense_id).to eq(expense.id)

    draft_line = draft_expense.expense_lines.first!
    expect(draft_line.update(expense: expense)).to be(false)
    expect(draft_line.errors[:base]).to include("Expense lines cannot be modified after the expense is posted")
    expect(draft_line.reload.expense_id).to eq(draft_expense.id)

    line.expense = draft_expense
    expect { line.destroy }.not_to change(ExpenseLine, :count)
    expect(line.errors[:base]).to include("Expense lines cannot be deleted after the expense is posted")
  end

  it "covers nil amounts, unposted line mutations, and Expense multi-line helper edge cases" do
    blank_line = ExpenseLine.new
    expect(blank_line.amount).to be_nil
    expect(blank_line.formatted_amount).to be_nil
    expect(blank_line).not_to be_valid

    draft = create(:expense, property: property, expense_kind: "repairs", amount_cents: 10_000, posted_at: nil)
    draft_line = draft.expense_lines.first!
    draft_line.update!(amount_cents: 12_000, memo: "Updated draft line")
    expect(draft_line.reload.amount_cents).to eq(12_000)
    expect { draft_line.destroy! }.to change(ExpenseLine, :count).by(-1)

    empty_exp = Expense.new
    expect(empty_exp).not_to be_valid
    expect(empty_exp.property_ids).to eq([])
    expect(empty_exp.covers_property?(nil)).to be(false)
    expect(empty_exp.reimbursable_cents_for_property(nil)).to eq(0)
    expect(empty_exp.eligible_tenancies).to be_empty

    cross_entity = build(:expense, entity: entity, property: foreign_property, expense_kind: "repairs", amount_cents: 5000)
    cross_entity.expense_lines.clear
    expect(cross_entity).not_to be_valid
    expect(cross_entity.errors[:property]).to include("must belong to the expense entity")

    lineless = build(:expense, entity: entity, property: property, rentable_unit: unit, expense_kind: "repairs", amount_cents: 5000)
    lineless.expense_lines.clear
    expect(lineless.reimbursable_cents_for_property(other_property.id)).to eq(0)
    expect(lineless.reimbursable_cents_for_property(property.id, other_unit.id)).to eq(0)
    expect(lineless.reimbursable_cents_for_property(property.id, unit.id)).to eq(5000)
    expect(lineless.eligible_tenancies).to be_empty
  end
end
