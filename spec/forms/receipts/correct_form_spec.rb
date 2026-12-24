require "rails_helper"

RSpec.describe Receipts::CorrectForm, type: :model do
  let(:entity) { create(:entity) }
  let(:unit) { create(:rentable_unit, property: create(:property, entity: entity)) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit, commencement_date: Date.new(2026, 1, 1)) }
  let(:payer) { create(:party, entity: entity, display_name: "Alice Walker") }
  let(:other_entity) { create(:entity) }
  let!(:receipt) do
    Receipts::CreateService.call(
      tenancy: tenancy, payer_party: payer, amount_cents: 200_000, received_on: Date.new(2026, 1, 10),
      payment_method: "zelle", external_reference: "ZEL100", memo: "January rent"
    ).value!.data[:receipt]
  end

  def form_with(params)
    described_class.new(receipt: receipt, params: params)
  end

  # The form must refuse, save nothing, and report exactly these errors.
  def expect_refusal(form, errors)
    expect { expect(form.save).to be_nil }.not_to change(Receipt, :count)
    expect(form.errors.to_hash).to eq(errors)
    expect(receipt.reload).not_to be_voided
  end

  it "starts from the receipt it corrects" do
    expect(described_class.new(receipt: receipt)).to have_attributes(
      tenancy_id: tenancy.id, payer_party_id: payer.id, payment_account_id: receipt.payment_account_id,
      amount: "2000.00", received_on: Date.new(2026, 1, 10), payment_method: "zelle",
      external_reference: "ZEL100", memo: "January rent"
    )
  end

  describe "#save" do
    it "replaces the receipt and keeps every field the request leaves out" do
      replacement = form_with({ amount: "2100.00" }).save

      expect(receipt.reload.superseded_by).to eq(replacement)
      expect(replacement).to have_attributes(
        amount_cents: 210_000, tenancy: tenancy, payer_party: payer, received_on: Date.new(2026, 1, 10),
        payment_method: "zelle", external_reference: "ZEL100", memo: "January rent"
      )
    end

    it "clears an optional field that is submitted blank" do
      expect(form_with({ external_reference: "", memo: "" }).save).to have_attributes(external_reference: nil, memo: nil)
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
                     payment_account: [ "must belong to the receipt entity" ]
    end

    it "refuses a deposit account that doesn't exist" do
      expect_refusal form_with({ payment_account_id: 0 }),
                     payment_account_id: [ "Payment account was not found" ]
    end

    it "names every blank required field at once" do
      form = form_with({ tenancy_id: "", payer_party_id: "", amount: "", received_on: "", payment_method: "" })

      expect_refusal form,
                     tenancy_id: [ "must be selected" ],
                     payer_party_id: [ "must be selected" ],
                     amount: [ "can't be blank" ],
                     received_on: [ "can't be blank" ],
                     payment_method: [ "can't be blank" ]
    end

    it "refuses a reference that another receipt has" do
      create(:receipt, tenancy: tenancy, payer_party: payer, entity: entity,
             payment_method: "zelle", external_reference: "ZEL200")

      expect_refusal form_with({ external_reference: "ZEL200" }), external_reference: [ "has already been taken" ]
    end

    it "says only that the period is closed when the reference is unchanged" do
      entity.update!(books_closed_through: Date.new(2026, 1, 31))
      form = form_with({ amount: "2100.00" })

      expect { expect(form.save).to be_nil }.not_to change(Receipt, :count)
      expect(form.errors.attribute_names).to eq([ :received_on ])
      expect(form.errors[:received_on].first).to start_with("Accounting period is closed through 2026-01-31.")
    end

    it "puts an error about the receipt itself on the form as a whole" do
      Receipts::VoidService.call(receipt: receipt)
      form = form_with({ amount: "2100.00" })

      expect(form.save).to be_nil
      expect(form.errors.to_hash).to eq(base: [ "Cannot correct a voided receipt" ])
    end
  end
end
