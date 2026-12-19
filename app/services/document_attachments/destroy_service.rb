module DocumentAttachments
  class DestroyService
    def self.call(entity:, document_attachment:)
      new(entity: entity, document_attachment: document_attachment).call
    end

    def initialize(entity:, document_attachment:)
      @entity = entity
      @document_attachment = document_attachment
    end

    def call
      unless document_attachment && document_attachment.entity_id == entity&.id
        return ServiceResult.failure(error: "Attachment was not found.", code: :not_found)
      end

      if document_attachment.locked_by_accounting_period?
        return ServiceResult.failure(
          error: "Cannot delete attachment because its accounting period is closed (books closed through #{entity.books_closed_through}).",
          code: :period_locked
        )
      end

      if document_attachment.destroy
        ServiceResult.success(document_attachment: document_attachment)
      else
        ServiceResult.failure(
          error: document_attachment.errors.full_messages.to_sentence.presence || "Could not delete attachment.",
          code: :destroy_failed
        )
      end
    end

    private

      attr_reader :entity, :document_attachment
  end
end
