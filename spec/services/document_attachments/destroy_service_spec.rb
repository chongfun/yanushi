require "rails_helper"

RSpec.describe DocumentAttachments::DestroyService do
  let(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:expense) { create(:expense, entity: entity, property: property, paid_on: Date.new(2025, 3, 1)) }

  describe ".call" do
    it "deletes an unlocked attachment" do
      attachment = create(:document_attachment, entity: entity, attachable: expense, category: "receipt")

      result = described_class.call(entity: entity, document_attachment: attachment)

      expect(result).to be_success
      expect(DocumentAttachment.exists?(attachment.id)).to be(false)
    end

    it "returns not_found for nil or cross-entity attachment" do
      other_entity = create(:entity)
      other_attachment = create(:document_attachment, entity: other_entity, attachable: create(:property, entity: other_entity), category: "tax_bill")

      expect(described_class.call(entity: entity, document_attachment: nil).failure.code).to eq(:not_found)
      expect(described_class.call(entity: nil, document_attachment: other_attachment).failure.code).to eq(:not_found)
      expect(described_class.call(entity: entity, document_attachment: other_attachment).failure.code).to eq(:not_found)
      expect(DocumentAttachment.exists?(other_attachment.id)).to be(true)
    end

    it "returns destroy_failed if destroy returns false" do
      attachment = create(:document_attachment, entity: entity, attachable: expense, category: "receipt")
      allow(attachment).to receive(:destroy).and_return(false)

      result = described_class.call(entity: entity, document_attachment: attachment)

      expect(result).to be_failure
      expect(result.failure.code).to eq(:destroy_failed)
    end

    it "refuses deletion when accounting period is closed" do
      attachment = create(:document_attachment, entity: entity, attachable: expense, category: "receipt")
      entity.update!(books_closed_through: Date.new(2025, 12, 31))

      result = described_class.call(entity: entity, document_attachment: attachment.reload)

      expect(result).to be_failure
      expect(result.failure.code).to eq(:period_locked)
      expect(DocumentAttachment.exists?(attachment.id)).to be(true)
    end
  end
end
