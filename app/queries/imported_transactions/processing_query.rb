module ImportedTransactions
  class ProcessingQuery
    include ConsistentRead

    ProcessingResult = Data.define(
      :processing_documents,
      :failed_documents,
      :processing_count,
      :failed_count,
      :review_count,
      :history_count,
      :inbox_revision
    )

    def initialize(entity:)
      @entity = entity
    end

    def call
      read_consistently(entity) do |revision|
        processing_documents = entity.source_documents.processing.order(created_at: :desc).to_a
        failed_documents = entity.source_documents.failed.order(created_at: :desc).to_a

        ProcessingResult.new(
          processing_documents: processing_documents,
          failed_documents: failed_documents,
          processing_count: processing_documents.size,
          failed_count: failed_documents.size,
          review_count: entity.imported_transactions.reviewable.count,
          history_count: entity.imported_transactions.confirmed.count,
          inbox_revision: revision
        )
      end
    end

    private

      attr_reader :entity
  end
end
