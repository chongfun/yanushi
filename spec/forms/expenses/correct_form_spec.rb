require "rails_helper"

RSpec.describe Expenses::CorrectForm, type: :model do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:second_property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:other_entity) { create(:entity) }
  let(:operating) { entity.default_operating_account }
  let(:single) do
    Expenses::CreateService.call(
      entity: entity, property: property, rentable_unit: unit, payment_account: operating, expense_kind: "utilities",
      amount_cents: 30_000, paid_on: Date.new(2026, 1, 10), vendor_name: "City Water",
      external_reference: "INV-7", description: "January bill"
    ).value!.data[:expense]
  end
  let(:split) do
    Expenses::CreateService.call(
      entity: entity, payment_account: operating, amount_cents: 90_000, paid_on: Date.new(2026, 1, 10), vendor_name: "Umbrella Insurance",
      lines: [
        { property: property, rentable_unit: unit, line_kind: "insurance", amount_cents: 50_000, memo: "Unit policy" },
        { property: second_property, line_kind: "insurance", amount_cents: 40_000 }
      ]
    ).value!.data[:expense]
  end

  def form_for(expense, params)
    described_class.new(expense: expense, params: params)
  end

  def line_values(lines)
    lines.map { |l| [ l.property_id, l.rentable_unit_id, l.line_kind, l.memo ] }
  end

  # The form must refuse, save nothing, and report exactly these errors.
  def expect_refusal(form, expense, errors)
    expect { expect(form.save).to be_nil }.not_to change { [ Expense.count, JournalEntry.count ] }
    expect(form.errors.to_hash).to eq(errors)
    expect(expense.reload).to be_active
  end

  it "starts from the expense it corrects" do
    form = described_class.new(expense: single)

    expect(form).not_to be_split
    expect(form).to have_attributes(
      property_id: property.id, rentable_unit_id: unit.id, payment_account_id: operating.id, expense_kind: "utilities",
      amount: "300.00", paid_on: Date.new(2026, 1, 10), vendor_name: "City Water",
      external_reference: "INV-7", description: "January bill"
    )
  end

  it "starts from the lines of a split" do
    form = described_class.new(expense: split)

    expect(form).to be_split
    expect(form.lines.map(&:amount)).to eq([ "500.00", "400.00" ])
    expect(line_values(form.lines)).to eq([
      [ property.id, unit.id, "insurance", "Unit policy" ],
      [ second_property.id, nil, "insurance", nil ]
    ])
  end

  describe "#save for one property and category" do
    it "replaces the expense and keeps every field the request leaves out" do
      replacement = form_for(single, { amount: "310.00" }).save

      expect(single.reload.superseded_by).to eq(replacement)
      expect(replacement).to have_attributes(
        amount_cents: 31_000, property: property, rentable_unit: unit, payment_account: operating, expense_kind: "utilities",
        paid_on: Date.new(2026, 1, 10), vendor_name: "City Water", external_reference: "INV-7", description: "January bill"
      )
    end

    it "clears an optional field that is submitted blank" do
      replacement = form_for(single, { rentable_unit_id: "", vendor_name: "", external_reference: "", description: "" }).save

      expect(replacement).to have_attributes(rentable_unit: nil, vendor_name: nil, external_reference: nil, description: nil)
    end

    it "names every blank required field at once" do
      expect_refusal form_for(single, { expense_kind: "", amount: "", paid_on: "" }), single,
                     amount_cents: [ "can't be blank" ],
                     paid_on: [ "can't be blank" ],
                     expense_kind: [ "can't be blank" ]
    end

    it "refuses a blank property, another entity's, and a unit elsewhere" do
      foreign = create(:property, entity: other_entity)
      elsewhere = create(:rentable_unit, property: second_property)

      [ "", foreign.id ].each do |id|
        expect_refusal form_for(single, { property_id: id }), single, property_id: [ "must belong to your properties" ]
      end
      expect_refusal form_for(single, { rentable_unit_id: elsewhere.id }), single,
                     rentable_unit_id: [ "must belong to the selected property" ]
    end

    it "puts an account that doesn't exist or belongs to another entity on the account's field" do
      foreign = create(:account, :operating_cash, entity: other_entity)

      [ 0, foreign.id ].each do |id|
        expect_refusal form_for(single, { payment_account_id: id }), single,
                       payment_account_id: [ "Payment account was not found" ]
      end
    end

    it "puts an error about the expense itself on the form as a whole" do
      Expenses::VoidService.call(expense: single)
      form = form_for(single, { amount: "310.00" })

      expect(form.save).to be_nil
      expect(form.errors.to_hash).to eq(base: [ "Expense has already been voided" ])
    end

    context "when a tenant was billed for part of it" do
      let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1)) }

      before do
        Charges::CreateReimbursementService.call(
          expense: single, tenancy: tenancy, amount_cents: 20_000, charge_date: Date.new(2026, 1, 10)
        ).value!
      end

      it "puts each conflict on the field that causes it" do
        other_unit = create(:rentable_unit, property: property, name: "Unit 99")

        {
          { amount: "100.00" } => :amount,
          { property_id: second_property.id, rentable_unit_id: "" } => :property_id,
          { rentable_unit_id: other_unit.id } => :rentable_unit_id
        }.each do |changes, field|
          form = form_for(single, changes)

          expect { expect(form.save).to be_nil }.not_to change(Expense, :count)
          expect(form.errors.attribute_names).to eq([ field ])
        end
      end

      it "puts a conflict with the lines of a split on the form as a whole" do
        lines = [ { "property_id" => second_property.id, "line_kind" => "utilities", "amount" => "300.00" } ]
        form = form_for(single, { split_mode: "1", expense_lines_attributes: lines })

        expect(form.save).to be_nil
        expect(form.errors.attribute_names).to eq([ :base ])
        expect(form.errors[:base].sole).to include("belongs to a property removed from the corrected expense")
      end
    end
  end

  describe "#save for a split" do
    it "keeps the lines when the request leaves them out" do
      replacement = form_for(split, { vendor_name: "Umbrella Insurance Co" }).save

      expect(replacement.vendor_name).to eq("Umbrella Insurance Co")
      expect(replacement.amount_cents).to eq(90_000)
      expect(line_values(replacement.expense_lines)).to eq(line_values(split.expense_lines))
    end

    it "turns a single expense into a split" do
      lines = {
        "0" => { "property_id" => property.id.to_s, "line_kind" => "utilities", "amount" => "100.00" },
        "1" => { "property_id" => second_property.id.to_s, "line_kind" => "utilities", "amount" => "200.00" }
      }

      replacement = form_for(single, { split_mode: "1", expense_lines_attributes: lines }).save

      expect(replacement.expense_lines.map(&:amount_cents)).to eq([ 10_000, 20_000 ])
    end

    it "turns a split into a single expense, with the page's switch or without it" do
      [ { split_mode: "0" }, {} ].each do |switch|
        form = form_for(split, { property_id: property.id, rentable_unit_id: "", expense_kind: "insurance" }.merge(switch))

        expect(form).not_to be_split
        expect(form.lines).to be_empty
      end

      replacement = form_for(split, { split_mode: "0", property_id: property.id, expense_kind: "insurance" }).save
      expect(replacement).not_to be_split
      expect(replacement).to have_attributes(property: property, expense_kind: "insurance", amount_cents: 90_000)
    end

    it "refuses a split whose lines were all removed" do
      removed = { "0" => { "property_id" => property.id, "line_kind" => "insurance", "amount" => "900.00", "_destroy" => "1" } }

      [
        { split_mode: "1" },
        { split_mode: "1", expense_lines_attributes: removed },
        { expense_lines_attributes: removed }
      ].each { |params| expect_refusal form_for(split, params), split, base: [ "At least one split line is required" ] }
    end

    it "puts each service error on the field it is about, or on the form as a whole" do
      {
        { paid_on: "" } => { paid_on: [ "Invalid paid_on date" ] },
        { amount: "-5" } => { amount: [ "Expense amount must be greater than zero" ] },
        { amount: "100.00" } => { base: [ "Split lines total must equal the expense amount" ] },
        { payment_account_id: 0 } => { payment_account_id: [ "Payment account was not found" ] }
      }.each { |changes, errors| expect_refusal form_for(split, changes), split, errors }
    end

    it "marks an account that has since become inactive" do
      card = create(:account, :credit_card, entity: entity, active: false)

      expect_refusal form_for(split, { payment_account_id: card.id }), split, payment_account: [ "must be active" ]
    end
  end
end
