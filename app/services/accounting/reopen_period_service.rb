module Accounting
  class ReopenPeriodService
    def self.call(entity:, performed_by:, reason:, closed_through: nil)
      new(
        entity: entity,
        performed_by: performed_by,
        reason: reason,
        closed_through: closed_through
      ).call
    end

    def initialize(entity:, performed_by:, reason:, closed_through: nil)
      @entity = entity
      @performed_by = performed_by
      @reason = reason.to_s.strip
      @raw_closed_through = closed_through
    end

    def call
      if reason.blank?
        return ServiceResult.failure(error: "A reason is required to reopen a closed accounting period.", code: :invalid_input)
      end

      target_date = nil # : Date?
      if raw_closed_through.present?
        target_date = parse_date(raw_closed_through)
        unless target_date
          return ServiceResult.failure(error: "Reopen target date must be a valid date.", code: :invalid_input)
        end
      end

      # Acquire the exclusive period advisory lock BEFORE locking the entity row
      # so the global lock order (domain rows -> PeriodLock -> entities row lock)
      # stays strictly acyclic with callers like ImportedTransactions::ConfirmService.
      Entity.transaction do
        Accounting::PeriodLock.acquire_exclusive!(entity.id)
        entity.lock!("FOR NO KEY UPDATE")
        previous = entity.books_closed_through
        if previous.nil?
          return ServiceResult.failure(error: "Accounting period is not currently closed.", code: :not_closed)
        end

        if target_date && target_date >= previous
          return ServiceResult.failure(
            error: "Reopen target date must be earlier than the current closed-through date (#{previous}).",
            code: :invalid_date
          )
        end

        entity.update!(books_closed_through: target_date)
        event = entity.accounting_period_events.create!(
          performed_by: performed_by,
          action: "reopen",
          previous_closed_through: previous,
          closed_through: target_date,
          reason: reason
        )

        ServiceResult.success(entity: entity, event: event)
      end
    rescue ActiveRecord::RecordInvalid => e
      ServiceResult.failure(error: e.record.errors.full_messages.to_sentence, code: :validation_error)
    end

    private

      attr_reader :entity, :performed_by, :reason, :raw_closed_through

      def parse_date(val)
        return nil if val.blank?
        return val if val.is_a?(Date)
        return val.to_date if val.respond_to?(:to_date)

        Date.parse(val.to_s)
      rescue ArgumentError, Date::Error
        nil
      end
  end
end
