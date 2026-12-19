module Transfers
  class CorrectService
    def self.call(
      transfer:,
      from_account: nil,
      from_account_id: nil,
      to_account: nil,
      to_account_id: nil,
      amount: nil,
      amount_cents: nil,
      occurred_on: nil,
      memo: :not_set,
      external_reference: :not_set
    )
      new(
        transfer: transfer,
        from_account: from_account,
        from_account_id: from_account_id,
        to_account: to_account,
        to_account_id: to_account_id,
        amount: amount,
        amount_cents: amount_cents,
        occurred_on: occurred_on,
        memo: memo,
        external_reference: external_reference
      ).call
    end

    def initialize(
      transfer:,
      from_account: nil,
      from_account_id: nil,
      to_account: nil,
      to_account_id: nil,
      amount: nil,
      amount_cents: nil,
      occurred_on: nil,
      memo: :not_set,
      external_reference: :not_set
    )
      @transfer = transfer
      @from_account = from_account
      @from_account_id = from_account_id
      @to_account = to_account
      @to_account_id = to_account_id
      @raw_amount = amount
      @raw_amount_cents = amount_cents
      @raw_occurred_on = occurred_on
      @occurred_on = parse_date(occurred_on)
      @raw_memo = memo
      @raw_external_reference = external_reference
    end

    def call
      unless transfer.is_a?(Transfer) && transfer.persisted? && !transfer.destroyed?
        return ServiceResult.failure(error: "Transfer must be a persisted Transfer record", code: :invalid_source)
      end

      journal_entry = transfer.journal_entries.find_by(event_type: "transfer_posted")
      unless journal_entry
        return ServiceResult.failure(error: "Journal entry not found for transfer", code: :not_found)
      end

      if raw_occurred_on.present? && occurred_on.nil?
        return ServiceResult.failure(error: "Transfer date must be a valid date", code: :invalid_input)
      end

      entity = transfer.entity
      target_from = resolve_target_account(entity, from_account, from_account_id, transfer.from_account, "Source")
      return target_from if target_from.is_a?(Dry::Monads::Result::Failure)

      target_to = resolve_target_account(entity, to_account, to_account_id, transfer.to_account, "Destination")
      return target_to if target_to.is_a?(Dry::Monads::Result::Failure)

      target_date = occurred_on || transfer.occurred_on
      target_memo = raw_memo == :not_set ? transfer.memo : raw_memo.to_s.strip.presence
      target_ref = raw_external_reference == :not_set ? transfer.external_reference : raw_external_reference.to_s.strip.presence

      resolved_cents = resolve_amount_cents
      return ServiceResult.failure(error: "Amount must be greater than zero", code: :invalid_amount) if resolved_cents.nil? || resolved_cents <= 0

      replacement = nil # : Transfer?
      failure_result = nil # : Dry::Monads::Result::Failure?

      transfer.with_lock do
        if transfer.superseded?
          existing_rep = transfer.superseded_by
          if existing_rep && identical_replacement?(existing_rep, target_from, target_to, resolved_cents, target_date, target_memo, target_ref)
            return ServiceResult.success(original: transfer, replacement: existing_rep, transfer: existing_rep)
          end
          failure_result = ServiceResult.failure(error: "Cannot correct an already superseded transfer", code: :already_superseded)
          raise ActiveRecord::Rollback
        end

        if transfer.voided?
          failure_result = ServiceResult.failure(error: "Cannot correct a voided transfer", code: :already_voided)
          raise ActiveRecord::Rollback
        end

        rev_res = Accounting::ReverseEntryService.call(
          journal_entry: journal_entry,
          occurred_on: transfer.occurred_on,
          description: "Corrected by replacement transfer"
        )
        unless rev_res.success?
          failure_result = rev_res
          raise ActiveRecord::Rollback
        end

        transfer.update_columns(voided_at: Time.current)

        create_res = Transfers::CreateService.call(
          entity: entity,
          from_account: target_from,
          to_account: target_to,
          amount_cents: resolved_cents,
          occurred_on: target_date,
          memo: target_memo,
          external_reference: target_ref
        )

        unless create_res.success?
          failure_result = create_res
          raise ActiveRecord::Rollback
        end

        created_replacement = create_res.value!.data[:transfer]
        unless created_replacement
          failure_result = ServiceResult.failure(error: "Failed to create replacement transfer", code: :correction_failed)
          raise ActiveRecord::Rollback
        end

        replacement = created_replacement
        transfer.update_columns(superseded_by_id: created_replacement.id)
      end

      if (f = failure_result)
        f
      elsif replacement
        ServiceResult.success(original: transfer, replacement: replacement, transfer: replacement)
      else
        ServiceResult.failure(error: "Failed to correct transfer", code: :correction_failed)
      end
    end

    private

      attr_reader :transfer, :from_account, :from_account_id, :to_account, :to_account_id,
                  :raw_amount, :raw_amount_cents, :raw_occurred_on, :occurred_on,
                  :raw_memo, :raw_external_reference

      def resolve_target_account(entity, account_obj, account_id_val, fallback, label)
        if account_obj.present?
          return ServiceResult.failure(error: "#{label} account was not found", code: :validation_error) unless account_obj.is_a?(Account)
          return ServiceResult.failure(error: "#{label} account does not belong to entity", code: :ownership_mismatch) if account_obj.entity_id != entity.id

          return account_obj
        end

        if account_id_val.present?
          account = entity.accounts.find_by(id: account_id_val)
          return ServiceResult.failure(error: "#{label} account was not found", code: :validation_error) if account.nil?

          return account
        end

        fallback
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
        else
          transfer.amount_cents
        end
      end

      def identical_replacement?(rep, f_acc, t_acc, cents, date, memo_val, ref_val)
        rep.from_account_id == f_acc.id &&
          rep.to_account_id == t_acc.id &&
          rep.amount_cents == cents &&
          rep.occurred_on == date &&
          rep.memo.to_s.strip == memo_val.to_s.strip &&
          rep.external_reference.to_s.strip == ref_val.to_s.strip
      end
  end
end
