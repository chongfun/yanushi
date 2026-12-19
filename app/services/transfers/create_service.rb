module Transfers
  class CreateService
    def self.call(
      entity:,
      from_account: nil,
      from_account_id: nil,
      to_account: nil,
      to_account_id: nil,
      occurred_on:,
      amount_cents: nil,
      amount: nil,
      memo: nil,
      external_reference: nil
    )
      new(
        entity: entity,
        from_account: from_account,
        from_account_id: from_account_id,
        to_account: to_account,
        to_account_id: to_account_id,
        occurred_on: occurred_on,
        amount_cents: amount_cents,
        amount: amount,
        memo: memo,
        external_reference: external_reference
      ).call
    end

    def initialize(
      entity:,
      from_account: nil,
      from_account_id: nil,
      to_account: nil,
      to_account_id: nil,
      occurred_on:,
      amount_cents: nil,
      amount: nil,
      memo: nil,
      external_reference: nil
    )
      @entity = entity
      @from_account = from_account
      @from_account_id = from_account_id
      @to_account = to_account
      @to_account_id = to_account_id
      @raw_occurred_on = occurred_on
      @occurred_on = parse_date(occurred_on)
      @raw_amount_cents = amount_cents
      @raw_amount = amount
      @memo = memo.to_s.strip.presence
      @external_reference = external_reference.to_s.strip.presence
    end

    def call
      return ServiceResult.failure(error: "Entity is required", code: :invalid_input) unless entity.is_a?(Entity)
      return ServiceResult.failure(error: "Transfer date is required", code: :invalid_input) if raw_occurred_on.blank?
      return ServiceResult.failure(error: "Transfer date must be a valid date", code: :invalid_input) unless occurred_on

      resolved_cents = resolve_amount_cents
      return ServiceResult.failure(error: "Amount must be greater than zero", code: :invalid_amount) if resolved_cents.nil? || resolved_cents <= 0

      resolved_from = resolve_account(from_account, from_account_id)
      return ServiceResult.failure(error: "Source account not found", code: :invalid_input) unless resolved_from

      resolved_to = resolve_account(to_account, to_account_id)
      return ServiceResult.failure(error: "Destination account not found", code: :invalid_input) unless resolved_to

      created_transfer = nil # : Transfer?
      journal_entry = nil # : JournalEntry?
      failure_result = nil # : Dry::Monads::Result::Failure?

      Transfer.transaction do
        transfer = entity.transfers.build(
          from_account: resolved_from,
          to_account: resolved_to,
          amount_cents: resolved_cents,
          occurred_on: occurred_on,
          memo: memo,
          external_reference: external_reference
        )

        unless transfer.save
          failure_result = ServiceResult.failure(
            data: { transfer: transfer },
            error: transfer.errors.full_messages.to_sentence,
            code: :validation_error
          )
          raise ActiveRecord::Rollback
        end

        postings = [
          Accounting::PostingSpec.new(
            account: transfer.to_account,
            amount_cents: transfer.amount_cents,
            memo: transfer.memo
          ),
          Accounting::PostingSpec.new(
            account: transfer.from_account,
            amount_cents: -transfer.amount_cents,
            memo: transfer.memo
          )
        ]

        post_res = Accounting::PostEntryService.call(
          entity: entity,
          source: transfer,
          event_type: "transfer_posted",
          occurred_on: transfer.occurred_on,
          postings: postings,
          description: transfer.memo.presence || "Transfer from #{transfer.from_account.name} to #{transfer.to_account.name}"
        )

        unless post_res.success?
          failure_result = ServiceResult.failure(
            data: { transfer: transfer },
            error: post_res.failure.error,
            code: post_res.failure.code
          )
          raise ActiveRecord::Rollback
        end

        posted_entry = post_res.value!.data[:journal_entry]
        unless posted_entry
          failure_result = ServiceResult.failure(error: "Failed to post transfer journal entry", code: :creation_failed)
          raise ActiveRecord::Rollback
        end

        journal_entry = posted_entry
        transfer.update_columns(posted_at: posted_entry.posted_at)
        created_transfer = transfer
      end

      if (f = failure_result)
        f
      elsif created_transfer && journal_entry
        ServiceResult.success(transfer: created_transfer, journal_entry: journal_entry)
      else
        ServiceResult.failure(error: "Failed to create transfer", code: :creation_failed)
      end
    end

    private

      attr_reader :entity, :from_account, :from_account_id, :to_account, :to_account_id,
                  :raw_occurred_on, :occurred_on, :raw_amount_cents, :raw_amount, :memo, :external_reference

      def resolve_account(account_obj, account_id_val)
        return account_obj if account_obj.is_a?(Account)
        return entity.accounts.find_by(id: account_id_val) if account_id_val.present?

        nil
      end

      def parse_date(val)
        return nil if val.blank?
        return val if val.is_a?(Date)
        return val.to_date if val.respond_to?(:to_date)

        Date.parse(val.to_s)
      rescue ArgumentError, Date::Error
        nil
      end

      def resolve_amount_cents
        if raw_amount_cents.present?
          return nil unless raw_amount_cents.is_a?(Integer) && raw_amount_cents.positive?

          raw_amount_cents
        elsif raw_amount.present?
          str = raw_amount.is_a?(Numeric) ? raw_amount.to_s : raw_amount.to_s.strip
          return nil unless str.match?(/\A\d+(\.\d{1,2})?\z/)

          cents = (BigDecimal(str) * 100).round
          cents.positive? ? cents : nil
        end
      end
  end
end
