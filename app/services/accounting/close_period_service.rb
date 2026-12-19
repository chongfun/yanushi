module Accounting
  class ClosePeriodService
    def self.call(entity:, closed_through:, performed_by:, reason: nil)
      new(
        entity: entity,
        closed_through: closed_through,
        performed_by: performed_by,
        reason: reason
      ).call
    end

    def initialize(entity:, closed_through:, performed_by:, reason: nil)
      @entity = entity
      @raw_closed_through = closed_through
      @performed_by = performed_by
      @reason = reason
    end

    def call
      target_date = parse_date(raw_closed_through)
      unless target_date
        return ServiceResult.failure(error: "Close date must be a valid date.", code: :invalid_input)
      end

      # Acquire the exclusive period advisory lock BEFORE locking the entity row
      # so the global lock order (domain rows -> PeriodLock -> entities row lock)
      # stays strictly acyclic with callers like ImportedTransactions::ConfirmService.
      Entity.transaction do
        Accounting::PeriodLock.acquire_exclusive!(entity.id)
        entity.lock!("FOR NO KEY UPDATE")
        previous = entity.books_closed_through
        if previous.present? && target_date <= previous
          return ServiceResult.failure(
            error: "New close date must be after the current closed-through date (#{previous}).",
            code: :invalid_date
          )
        end

        entity.update!(books_closed_through: target_date)
        event = entity.accounting_period_events.create!(
          performed_by: performed_by,
          action: "close",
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

      attr_reader :entity, :raw_closed_through, :performed_by, :reason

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
