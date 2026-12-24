require "rails_helper"

RSpec.describe Transfer, type: :model do
  let(:entity) { create(:entity) }
  let(:operating) { entity.default_operating_account }
  let(:escrow) { create(:account, :escrow_cash, entity: entity, name: "Tenant Escrow") }
  let(:card) { create(:account, :credit_card, entity: entity, name: "Ink Card") }
  let(:system_expense) { entity.accounts.find_by!(key: "expense_repairs") }

  describe "associations & validations" do
    it "is valid with distinct active financial accounts in the same entity" do
      transfer = build(:transfer, entity: entity, from_account: operating, to_account: escrow, amount_cents: 15_000)
      expect(transfer).to be_valid
    end

    it "rejects identical from and to accounts" do
      transfer = build(:transfer, entity: entity, from_account: operating, to_account: operating)
      expect(transfer).not_to be_valid
      expect(transfer.errors[:to_account]).to include("must differ from the source account")
    end

    it "rejects accounts belonging to another entity" do
      other_entity = create(:entity)
      other_escrow = create(:account, :escrow_cash, entity: other_entity)
      transfer = build(:transfer, entity: entity, from_account: operating, to_account: other_escrow)
      expect(transfer).not_to be_valid
      expect(transfer.errors[:to_account]).to include("must belong to the same entity")
    end

    it "rejects non-financial system accounts" do
      transfer = build(:transfer, entity: entity, from_account: operating, to_account: system_expense)
      expect(transfer).not_to be_valid
      expect(transfer.errors[:to_account]).to include("must be a financial account (checking, escrow, or credit card)")
    end

    it "rejects inactive accounts on create" do
      inactive_card = create(:account, :credit_card, entity: entity, active: false)
      transfer = build(:transfer, entity: entity, from_account: operating, to_account: inactive_card)
      expect(transfer).not_to be_valid
      expect(transfer.errors[:to_account]).to include("must be active")
    end

    it "rejects superseded_by from another entity" do
      other_transfer = create(:transfer)
      transfer = build(:transfer, entity: entity, from_account: operating, to_account: card, superseded_by: other_transfer)
      expect(transfer).not_to be_valid
      expect(transfer.errors[:superseded_by]).to include("must belong to the same entity")
    end

    it "normalizes blank memo and external_reference and parses dollar amounts" do
      transfer = build(:transfer, entity: entity, from_account: operating, to_account: escrow, memo: "   ", external_reference: "   ")
      transfer.amount = "123.45"
      transfer.valid?
      expect(transfer.amount_cents).to eq(12_345)
      expect(transfer.amount).to eq(BigDecimal("123.45"))
      expect(transfer.memo).to be_nil
      expect(transfer.external_reference).to be_nil

      transfer.amount = 250.5
      expect(transfer.amount_cents).to eq(25_050)

      transfer.amount = "bad"
      expect(transfer.amount_cents).to be_nil
      expect(transfer.amount).to be_nil

      transfer.amount = ""
      expect(transfer.amount_cents).to be_nil
    end

    it "rejects wrong-entity, non-financial, and inactive from_accounts" do
      other_entity = create(:entity)
      other_op = create(:account, :operating_cash, entity: other_entity)
      t1 = build(:transfer, entity: entity, from_account: other_op, to_account: escrow)
      expect(t1).not_to be_valid
      expect(t1.errors[:from_account]).to include("must belong to the same entity")

      t2 = build(:transfer, entity: entity, from_account: system_expense, to_account: escrow)
      expect(t2).not_to be_valid
      expect(t2.errors[:from_account]).to include("must be a financial account (checking, escrow, or credit card)")

      inactive_op = create(:account, :operating_cash, entity: entity, active: false)
      t3 = build(:transfer, entity: entity, from_account: inactive_op, to_account: escrow)
      expect(t3).not_to be_valid
      expect(t3.errors[:from_account]).to include("must be active")
    end
  end

  describe "immutability & lifecycle" do
    it "prevents modifying accounting or lifecycle fields once posted and blocks destroy" do
      result = Transfers::CreateService.call(
        entity: entity,
        from_account: operating,
        to_account: escrow,
        amount: "200.00",
        occurred_on: Date.current,
        memo: "Initial transfer"
      )
      expect(result).to be_success
      transfer = result.value!.data[:transfer]

      expect(transfer.posted?).to be(true)
      expect(transfer.active?).to be(true)
      expect(transfer.voided?).to be(false)
      expect(transfer.superseded?).to be(false)
      expect(transfer.accounting_entity).to eq(entity)

      transfer.amount_cents = 50_000
      transfer.voided_at = Time.current
      transfer.posted_at = 1.day.ago
      other_transfer = create(:transfer, entity: entity, from_account: operating, to_account: escrow)
      transfer.superseded_by_id = other_transfer.id
      expect(transfer).not_to be_valid
      expect(transfer.errors[:base]).to include("Posted transfers are immutable records")
      expect(transfer.errors[:voided_at]).to be_present
      expect(transfer.errors[:posted_at]).to be_present
      expect(transfer.errors[:superseded_by_id]).to be_present

      expect { transfer.destroy }.not_to change(Transfer, :count)
      expect(transfer.errors[:base]).to be_present
    end

    it "names only the field that changed when a posted transfer is edited" do
      transfer = create(:transfer, entity: entity, from_account: operating, to_account: escrow)
      other_transfer = create(:transfer, entity: entity, from_account: operating, to_account: escrow)
      transfer.update_columns(posted_at: 1.day.ago)

      { voided_at: Time.current, posted_at: Time.current, superseded_by_id: other_transfer.id }.each do |attribute, value|
        transfer.reload
        expect(transfer.update(attribute => value)).to be(false)
        expect(transfer.errors.attribute_names).to eq([ attribute ])
      end

      transfer.reload
      expect(transfer.update(memo: "Changed")).to be(false)
      expect(transfer.errors.attribute_names).to eq([ :base ])
    end

    it "can't be deleted once it is marked posted" do
      transfer = create(:transfer, entity: entity, from_account: operating, to_account: escrow)
      transfer.update_columns(posted_at: Time.current)

      expect { expect(transfer.destroy).to be(false) }.not_to change(Transfer, :count)
      expect(transfer.errors[:base]).to eq([ "Cannot delete a posted transfer. Void it instead." ])
    end

    it "permits updating and destroying unposted draft transfers and skips relational checks on blank ids" do
      blank = Transfer.new
      expect(blank).not_to be_valid

      draft = create(:transfer, entity: entity, from_account: operating, to_account: escrow, memo: "Draft")
      draft.update!(memo: "Updated draft")
      expect(draft.reload.memo).to eq("Updated draft")
      expect { draft.destroy! }.to change(Transfer, :count).by(-1)
    end
  end
end
