module Transfers
  class CreateService
    def self.call(...)
      new(...).call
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
      @occurred_on = DateParser.parse(occurred_on)
      @raw_amount_cents = amount_cents
      @raw_amount = amount
      @memo = memo.to_s.strip.presence
      @external_reference = external_reference.to_s.strip.presence
    end

    def call
      return ServiceResult.failure(error: "Entity is required", code: :invalid_input) unless entity.is_a?(Entity)
      return ServiceResult.failure(error: "Transfer date is required", code: :invalid_input, field: :occurred_on) if raw_occurred_on.blank?
      return ServiceResult.failure(error: "Transfer date must be a valid date", code: :invalid_input, field: :occurred_on) unless occurred_on

      resolved_cents = resolve_amount_cents
      return ServiceResult.failure(error: "Amount must be greater than zero", code: :invalid_amount, field: :amount) if resolved_cents.nil? || resolved_cents <= 0

      resolved_from = resolve_account(from_account, from_account_id)
      return ServiceResult.failure(error: "Source account not found", code: :invalid_input, field: :from_account_id) unless resolved_from

      resolved_to = resolve_account(to_account, to_account_id)
      return ServiceResult.failure(error: "Destination account not found", code: :invalid_input, field: :to_account_id) unless resolved_to

      created_transfer = nil # : Transfer?
      journal_entry = nil # : JournalEntry?
      failure_result = nil # : ServiceResult::failed?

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
            code: :validation_error,
            field: failed_account_field(transfer)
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
            code: post_res.failure.code,
            field: (:occurred_on if post_res.failure.code == :period_closed)
          )
          raise ActiveRecord::Rollback
        end

        posted_entry = post_res.value!.data[:journal_entry]
        journal_entry = posted_entry
        transfer.update_columns(posted_at: posted_entry.posted_at)
        created_transfer = transfer
      end

      if (f = failure_result)
        f
      elsif created_transfer && journal_entry
        ServiceResult.success(transfer: created_transfer, journal_entry: journal_entry) #$ data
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

      # Nil when both accounts fail, since one message then covers two fields.
      def failed_account_field(transfer)
        case transfer.errors.attribute_names
        when [ :from_account ] then :from_account_id
        when [ :to_account ] then :to_account_id
        end
      end

      def resolve_amount_cents
        MoneyParser.resolve_cents(amount_cents: raw_amount_cents, amount: raw_amount, allow_zero: false).cents
      end
  end
end
