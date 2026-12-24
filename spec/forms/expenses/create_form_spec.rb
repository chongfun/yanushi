require "rails_helper"

RSpec.describe Expenses::CreateForm, type: :model do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity, address: "100 Main St") }
  let(:second_property) { create(:property, entity: entity, address: "200 Oak Ave") }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:other_entity) { create(:entity) }
  let(:operating) { entity.default_operating_account }
  let(:shared_params) do
    {
      payment_account_id: operating.id.to_s,
      amount: "1,500.00",
      paid_on: "2026-02-01",
      vendor_name: "City Water",
      external_reference: "INV-7",
      description: "January bill"
    }
  end

  def single_form(changes = {}, property_page: nil)
    params = { property_id: property.id.to_s, rentable_unit_id: "", expense_kind: "utilities", split_mode: "0" }
    described_class.new(entity: entity, property: property_page, params: shared_params.merge(params, changes))
  end

  def split_form(lines, changes = {}, property_page: nil)
    params = { split_mode: "1", expense_lines_attributes: lines }
    described_class.new(entity: entity, property: property_page, params: shared_params.merge(params, changes))
  end

  def line(changes = {})
    { "property_id" => property.id.to_s, "line_kind" => "insurance", "amount" => "1500.00", "_destroy" => "0" }.merge(changes)
  end

  # The form must refuse, save nothing, and report exactly these errors.
  def expect_refusal(form, errors)
    expect { expect(form.save).to be_nil }.not_to change { [ Expense.count, JournalEntry.count ] }
    expect(form.errors.to_hash).to eq(errors)
  end

  describe "#save with one property and category" do
    it "returns the posted expense" do
      expense = single_form({ rentable_unit_id: unit.id.to_s }).save

      expect(expense).to be_posted
      expect(expense).to have_attributes(
        entity: entity, property: property, rentable_unit: unit, payment_account: operating, expense_kind: "utilities",
        amount_cents: 150_000, paid_on: Date.new(2026, 2, 1), vendor_name: "City Water",
        external_reference: "INV-7", description: "January bill"
      )
    end

    it "uses the page's property when the form names none" do
      expect(single_form({ property_id: nil }, property_page: property).save.property).to eq(property)
    end

    it "refuses a property other than the page's" do
      expect_refusal single_form({ property_id: second_property.id }, property_page: property),
                     property_id: [ "must match route property" ]
    end

    it "refuses a blank property and another entity's" do
      foreign = create(:property, entity: other_entity)

      [ "", foreign.id ].each do |id|
        expect_refusal single_form({ property_id: id }), property_id: [ "must belong to your properties" ]
      end
    end

    it "refuses a unit of another property" do
      elsewhere = create(:rentable_unit, property: second_property)

      expect_refusal single_form({ rentable_unit_id: elsewhere.id }),
                     rentable_unit_id: [ "must belong to the selected property" ]
    end

    it "names every blank field at once, under the expense's labels" do
      form = single_form({ expense_kind: "", amount: "", paid_on: "" })

      expect_refusal form,
                     amount_cents: [ "can't be blank" ],
                     paid_on: [ "can't be blank" ],
                     expense_kind: [ "can't be blank" ]
      expect(form.errors.full_messages).to eq([ "Amount can't be blank", "Paid on can't be blank", "Category can't be blank" ])
    end

    it "puts an account that can't pay on the account's field" do
      foreign = create(:account, :operating_cash, entity: other_entity)
      inactive = create(:account, :operating_cash, entity: entity, active: false)

      expect_refusal single_form({ payment_account_id: foreign.id }), payment_account: [ "must belong to the expense entity" ]
      expect_refusal single_form({ payment_account_id: inactive.id }), payment_account: [ "must be active" ]
      expect_refusal single_form({ payment_account_id: 0 }), payment_account_id: [ "Payment account was not found" ]
    end

    it "puts a closed accounting period on the form as a whole" do
      entity.update!(books_closed_through: Date.new(2026, 2, 28))
      form = single_form

      expect(form.save).to be_nil
      expect(form.errors.attribute_names).to eq([ :base ])
      expect(form.errors[:base].sole).to start_with("Accounting period is closed through 2026-02-28.")
    end

    it "ignores lines when the page's switch is off" do
      form = single_form({ expense_lines_attributes: { "0" => line({ "line_kind" => "taxes" }) } })

      expect(form).not_to be_split
      expect(form.save.expense_kind).to eq("utilities")
    end

    it "keeps what was typed after a refusal" do
      form = single_form({ amount: "garbage", paid_on: "" })
      form.save

      expect(form).to have_attributes(property_id: property.id, expense_kind: "utilities", amount: "garbage", paid_on: "", vendor_name: "City Water")
    end
  end

  describe "#save with a split" do
    it "records each line, in order, and leaves out the ones the page removed" do
      lines = {
        "0" => line({ "line_kind" => "mortgage_interest", "amount" => "1200.00", "memo" => "Interest" }),
        "1" => line({ "amount" => "5.00", "_destroy" => "1" }),
        "2" => line({ "property_id" => second_property.id.to_s, "line_kind" => "mortgage_principal", "amount" => "300.00", "memo" => "" })
      }

      expense = split_form(lines).save

      expect(expense).to be_posted
      expect(expense.expense_lines.map { |l| [ l.property, l.line_kind, l.amount_cents, l.memo, l.position ] }).to eq([
        [ property, "mortgage_interest", 120_000, "Interest", 0 ],
        [ second_property, "mortgage_principal", 30_000, nil, 1 ]
      ])
    end

    it "is a split without the page's switch when the request has lines" do
      expect(split_form([ line ], { split_mode: nil })).to be_split
      expect(split_form([ line({ "_destroy" => "1" }) ], { split_mode: nil })).not_to be_split
    end

    it "gives a line without a property the page's own" do
      expense = split_form([ line({ "property_id" => "" }) ], property_page: property).save

      expect(expense.expense_lines.sole.property).to eq(property)
    end

    it "refuses a line for a property other than the page's" do
      expect_refusal split_form([ line({ "property_id" => second_property.id }) ], property_page: property),
                     base: [ "Split lines must belong to 100 Main St" ]
    end

    it "says once that the lines don't add up" do
      expect_refusal split_form([ line({ "amount" => "200.00" }) ]),
                     base: [ "Split lines total must equal the expense amount" ]
    end

    it "gives the service's reason for a line it can't use" do
      foreign = create(:property, entity: other_entity)

      {
        { "property_id" => foreign.id } => "Split line property was not found",
        { "property_id" => "" } => "Split line property was not found",
        { "line_kind" => "" } => "Split line category '' is invalid",
        { "amount" => "" } => "Every split line amount must be greater than zero"
      }.each do |changes, reason|
        form = split_form([ line(changes) ])

        expect { expect(form.save).to be_nil }.not_to change(Expense, :count)
        expect(form.errors[:base]).to include(reason)
      end
    end

    it "names every blank field at once, each with one message" do
      form = split_form([ line ], { amount: "", paid_on: "" })

      expect_refusal form, amount_cents: [ "can't be blank" ], paid_on: [ "can't be blank" ]
    end

    it "puts an account that can't pay on the account's field, with one message" do
      foreign = create(:account, :operating_cash, entity: other_entity)
      inactive = create(:account, :operating_cash, entity: entity, active: false)

      expect_refusal split_form([ line ], { payment_account_id: foreign.id }), payment_account: [ "must belong to the expense entity" ]
      expect_refusal split_form([ line ], { payment_account_id: inactive.id }), payment_account: [ "must be active" ]
      expect_refusal split_form([ line ], { payment_account_id: 0 }), payment_account_id: [ "Payment account was not found" ]
    end

    it "asks for a property and category when every line was removed" do
      expect_refusal split_form([]), property: [ "can't be blank" ], expense_kind: [ "can't be blank" ]
    end

    it "keeps the lines as typed after a refusal" do
      form = split_form([ line({ "amount" => "12x", "memo" => "Policy" }) ])
      form.save

      expect(form.lines.sole).to have_attributes(property_id: property.id, line_kind: "insurance", amount: "12x", memo: "Policy")
    end
  end
end
