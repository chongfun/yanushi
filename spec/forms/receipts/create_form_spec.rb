require "rails_helper"

RSpec.describe Receipts::CreateForm, type: :model do
  let(:entity) { create(:entity) }
  let(:unit) { create(:rentable_unit, property: create(:property, entity: entity)) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1)) }
  let(:payer) { create(:party, entity: entity, display_name: "Alice Walker") }
  let(:other_entity) { create(:entity) }
  let(:params) do
    {
      tenancy_id: tenancy.id.to_s,
      payer_party_id: payer.id.to_s,
      amount: "1,500.00",
      received_on: "2026-02-01",
      payment_method: "check",
      external_reference: "CHK99",
      memo: "Feb rent"
    }
  end

  def form_with(changes = {}, tenancy: nil)
    described_class.new(entity: entity, tenancy: tenancy, params: params.merge(changes))
  end

  # The form must refuse, save nothing, and report exactly these errors.
  def expect_refusal(form, errors)
    expect { expect(form.save).to be_nil }.not_to change(Receipt, :count)
    expect(form.errors.to_hash).to eq(errors)
  end

  describe "#save" do
    it "returns the posted receipt" do
      receipt = form_with.save

      expect(receipt).to be_posted
      expect(receipt).to have_attributes(
        entity: entity, tenancy: tenancy, payer_party: payer, amount_cents: 150_000,
        received_on: Date.new(2026, 2, 1), payment_method: "check", external_reference: "CHK99", memo: "Feb rent"
      )
    end

    it "uses the page's tenancy when the form names none" do
      expect(form_with({ tenancy_id: nil }, tenancy: tenancy).save.tenancy).to eq(tenancy)
    end

    it "refuses a tenancy other than the page's" do
      other = create(:tenancy, rentable_unit: create(:rentable_unit, property: unit.property))

      expect_refusal form_with({ tenancy_id: other.id }, tenancy: tenancy),
                     tenancy_id: [ "Submitted tenancy does not match route tenancy" ]
    end

    it "refuses another entity's tenancy" do
      foreign = create(:tenancy, rentable_unit: create(:rentable_unit, property: create(:property, entity: other_entity)))

      expect_refusal form_with({ tenancy_id: foreign.id }), tenancy_id: [ "Tenancy was not found" ]
    end

    it "refuses another entity's payer" do
      foreign = create(:party, entity: other_entity)

      expect_refusal form_with({ payer_party_id: foreign.id }), payer_party_id: [ "Payer was not found" ]
    end

    it "refuses another entity's deposit account" do
      foreign = create(:account, :operating_cash, entity: other_entity)

      expect_refusal form_with({ payment_account_id: foreign.id }),
                     payment_account_id: [ "Payment account was not found" ]
    end

    it "puts each service error on the field it is about" do
      {
        { tenancy_id: "" } => { tenancy_id: [ "Tenancy is required" ] },
        { payer_party_id: "" } => { payer_party_id: [ "Payer is required" ] },
        { received_on: "" } => { received_on: [ "Received on date is required" ] },
        { received_on: "soon" } => { received_on: [ "Received on must be a valid date" ] },
        { payment_method: "" } => { payment_method: [ "Payment method is required" ] },
        { amount: "" } => { amount: [ "Amount is required" ] },
        { amount: "-5" } => { amount: [ "Amount must be greater than 0" ] }
      }.each { |changes, errors| expect_refusal form_with(changes), errors }
    end

    it "takes the model's own errors, under the receipt's labels" do
      form_with.save
      again = form_with

      expect_refusal again, external_reference: [ "has already been taken" ]
      expect(again.errors.full_messages).to eq([ "Reference has already been taken" ])
    end

    it "puts a closed accounting period on the date" do
      entity.update!(books_closed_through: Date.new(2026, 2, 28))
      form = form_with

      expect { expect(form.save).to be_nil }.not_to change(Receipt, :count)
      expect(form.errors.attribute_names).to eq([ :received_on ])
      expect(form.errors[:received_on].first).to start_with("Accounting period is closed through 2026-02-28.")
    end

    it "puts an error with no field on the form as a whole" do
      allow(Receipts::CreateService).to receive(:call).and_return(
        ServiceResult.failure(error: "Amount could not be posted", code: :posting_error)
      )

      expect_refusal form_with, base: [ "Amount could not be posted" ]
    end

    it "keeps what was typed after a refusal" do
      form = form_with({ amount: "1e3" })
      form.save

      expect(form).to have_attributes(
        tenancy_id: tenancy.id, payer_party_id: payer.id, amount: "1e3", received_on: "2026-02-01",
        payment_method: "check", external_reference: "CHK99", memo: "Feb rent"
      )
    end
  end

  describe ".prefilled" do
    it "sets only the date without a tenancy" do
      form = described_class.prefilled(entity: entity)

      expect(form.attributes.compact).to eq("received_on" => Date.current)
    end

    it "starts from the tenancy's balance, only tenant and last payment method" do
      create(:tenancy_party, tenancy: tenancy, party: payer, role: "tenant", effective_from: tenancy.commencement_date)
      create(:receipt, tenancy: tenancy, payer_party: payer, entity: entity, payment_method: "ach")

      form = described_class.prefilled(entity: entity, tenancy: tenancy, balance_cents: 120_050)

      expect(form).to have_attributes(amount: "1200.50", payer_party_id: payer.id, payment_method: "ach")
    end

    it "suggests no amount when nothing is owed, and no payer among several tenants" do
      [ payer, create(:party, entity: entity) ].each do |party|
        create(:tenancy_party, tenancy: tenancy, party: party, role: "tenant", effective_from: tenancy.commencement_date)
      end

      form = described_class.prefilled(entity: entity, tenancy: tenancy, balance_cents: 0)

      expect(form).to have_attributes(amount: nil, payer_party_id: nil, payment_method: nil)
    end
  end
end
