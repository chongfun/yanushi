module ImportedTransactions
  # Reads several inbox queries as one snapshot. The block can run more than
  # once: it is retried while another session changes the inbox underneath it,
  # then run a final time under the entity's row lock.
  module ConsistentRead
    MAX_ATTEMPTS = 5

    private

      # Yields the inbox revision the block's reads belong to.
      def read_consistently(entity)
        MAX_ATTEMPTS.times do
          revision = entity.reload.inbox_revision
          result = yield revision
          return result if entity.reload.inbox_revision == revision
        end

        Entity.transaction do
          entity.lock!
          yield entity.inbox_revision
        end
      end
  end
end
