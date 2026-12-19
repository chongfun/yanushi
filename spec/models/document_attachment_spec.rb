require "rails_helper"

RSpec.describe DocumentAttachment, type: :model do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:expense) { create(:expense, entity: entity, property: property, paid_on: Date.new(2025, 6, 15)) }

  describe "validations" do
    it "is valid for Expense, Tenancy, and Property" do
      expect(build(:document_attachment, entity: entity, attachable: expense, category: "receipt")).to be_valid
      expect(build(:document_attachment, entity: entity, attachable: tenancy, category: "lease_agreement", filename: "lease.pdf")).to be_valid
      expect(build(:document_attachment, entity: entity, attachable: property, category: "form_1098", tax_year: 2025, filename: "1098.pdf")).to be_valid
    end

    it "requires file attachment and core metadata" do
      expect(build(:document_attachment, entity: entity, attachable: expense, file_bytes: nil)).not_to be_valid
      expect(build(:document_attachment, entity: entity, attachable: expense, filename: "   ")).not_to be_valid
      expect(build(:document_attachment, entity: entity, attachable: expense, content_type: "text/html")).not_to be_valid
      expect(build(:document_attachment, entity: entity, attachable: expense, byte_size: 0)).not_to be_valid
      expect(build(:document_attachment, entity: entity, attachable: expense, byte_size: DocumentAttachment::MAX_FILE_SIZE + 1)).not_to be_valid
      expect(build(:document_attachment, entity: entity, attachable: expense, sha256: nil)).not_to be_valid
    end

    it "rejects attachables belonging to another entity" do
      other_entity = create(:entity)
      other_expense = create(:expense, entity: other_entity, property: create(:property, entity: other_entity))

      attachment = build(:document_attachment, entity: entity, attachable: other_expense, category: "receipt")
      expect(attachment).not_to be_valid
      expect(attachment.errors[:attachable]).to include("must belong to the same entity")

      unowned = build(:document_attachment, entity: nil, attachable: expense, category: "receipt")
      expect(unowned).not_to be_valid

      wrong_type = build(:document_attachment, entity: entity, attachable: entity, category: "other")
      expect(wrong_type).not_to be_valid
    end

    it "restricts category values to the attachable type" do
      invalid = build(:document_attachment, entity: entity, attachable: expense, category: "form_1098")
      expect(invalid).not_to be_valid
      expect(invalid.errors[:category]).to include("is not valid for expense")
    end

    it "normalizes filename to basename and strips blank descriptions" do
      attachment = create(:document_attachment, entity: entity, attachable: expense, filename: "../../receipt.pdf", description: "   ")
      expect(attachment.filename).to eq("receipt.pdf")
      expect(attachment.description).to be_nil
    end
  end

  describe "#locked_by_accounting_period? and destroy protection" do
    it "locks Expense attachments when expense paid_on is in a closed period" do
      attachment = create(:document_attachment, entity: entity, attachable: expense, category: "receipt")
      expect(attachment.locked_by_accounting_period?).to be(false)

      entity.update!(books_closed_through: Date.new(2025, 12, 31))
      expect(attachment.reload.locked_by_accounting_period?).to be(true)
      expect(attachment.destroy).to be(false)
      expect(attachment.errors[:base].join).to include("Cannot delete attachment because its accounting period is closed")
    end

    it "locks Property attachments when tax_year is closed, but allows nil tax_year or open years" do
      locked_doc = create(:document_attachment, entity: entity, attachable: property, category: "tax_bill", tax_year: 2024)
      open_doc = create(:document_attachment, entity: entity, attachable: property, category: "tax_bill", tax_year: 2025)
      undated_doc = create(:document_attachment, entity: entity, attachable: property, category: "insurance_policy", tax_year: nil)

      entity.update!(books_closed_through: Date.new(2024, 12, 31))

      expect(locked_doc.reload.locked_by_accounting_period?).to be(true)
      expect(open_doc.reload.locked_by_accounting_period?).to be(false)
      expect(undated_doc.reload.locked_by_accounting_period?).to be(false)
      expect(described_class.new(attachable: property, tax_year: 2024).locked_by_accounting_period?).to be(false)
    end

    it "does not lock Tenancy attachments" do
      attachment = create(:document_attachment, entity: entity, attachable: tenancy, category: "lease_agreement")
      entity.update!(books_closed_through: Date.new(2025, 12, 31))
      expect(attachment.reload.locked_by_accounting_period?).to be(false)
    end
  end

  describe ".categories_for and #category_label" do
    it "returns attachable-specific categories and readable labels" do
      expect(described_class.categories_for(expense)).to eq(%w[receipt invoice other])
      expect(described_class.categories_for(tenancy)).to eq(%w[lease_agreement lease_addendum other])
      expect(described_class.categories_for(property)).to eq(%w[insurance_policy tax_bill form_1098 other])
      expect(described_class.categories_for(entity)).to eq(%w[other])
      expect(build(:document_attachment, attachable: expense, category: "invalid_cat")).not_to be_valid
      expect(build(:document_attachment, attachable: expense, category: nil)).not_to be_valid

      attachment = build(:document_attachment, category: "form_1098")
      expect(attachment.category_label).to eq("Form 1098")
    end
  end
end
