module RentTerms
  class ChangeService
    def self.call(tenancy:, entity: nil, amount_cents: nil, effective_from: nil, due_day: nil, frequency: nil, proration_method: nil, params: nil)
      p = (params || {}).to_h.symbolize_keys # : raw_params
      cents = amount_cents || p[:amount_cents]
      if cents.blank? && p[:amount].present?
        dollars = BigDecimal(p[:amount].to_s)
        cents = (dollars * 100).round
      end
      eff_from = effective_from || p[:effective_from]
      d_day = due_day || p[:due_day]
      freq = p[:frequency].presence || frequency.presence || "monthly"
      proration = proration_method.presence || p[:proration_method].presence

      new(tenancy: tenancy, amount_cents: cents, effective_from: eff_from, due_day: d_day, frequency: freq, proration_method: proration).call
    end

    def initialize(tenancy:, amount_cents:, effective_from:, due_day: nil, frequency: "monthly", proration_method: nil)
      @tenancy = tenancy
      @amount_cents = amount_cents
      @effective_from = if effective_from.is_a?(String)
        Date.parse(effective_from) rescue nil
      else
        effective_from
      end
      @due_day = due_day
      @frequency = frequency || "monthly"
      @requested_proration_method = proration_method.presence
    end

    def call
      unless effective_from
        return ServiceResult.failure(
          data: nil,
          error: "Effective from date is required",
          code: :validation_error,
          field: :effective_from
        )
      end

      new_term = nil # : RentTerm?

      rent_term = Tenancy.transaction do
        tenancy.reload
        tenancy.lock!

        if effective_from < tenancy.commencement_date
          return ServiceResult.failure(
            data: nil,
            error: "Effective from date cannot precede tenancy commencement date",
            code: :validation_error,
            field: :effective_from
          )
        end

        if tenancy.termination_date && effective_from > tenancy.termination_date
          return ServiceResult.failure(
            data: nil,
            error: "Effective from date cannot exceed tenancy termination date",
            code: :validation_error,
            field: :effective_from
          )
        end

        current_terms = tenancy.rent_terms.order(effective_from: :asc).lock
        previous_term = current_terms.find { |t| t.effective_until.nil? } || current_terms.last
        effective_proration = @requested_proration_method || previous_term&.proration_method || "none"

        if effective_from != effective_from.beginning_of_month && effective_proration == "none"
          return ServiceResult.failure(
            data: nil,
            error: "Rent change effective date must be the first day of a month (proration is not supported)",
            code: :validation_error,
            field: :effective_from
          )
        end

        # A mid-month change splits the month between the old and the new term,
        # so both must prorate; otherwise the old term would still charge a
        # full month on top of the prorated new rent.
        if effective_from != effective_from.beginning_of_month && previous_term&.proration_none?
          return ServiceResult.failure(
            data: nil,
            error: "The current rent term isn't prorated, so a mid-month change would charge its full month plus the new rent. Start the change on the first of a month instead.",
            code: :validation_error,
            field: :effective_from
          )
        end

        conflicting_charge = tenancy.charges.where(charge_kind: "rent").active.where("service_period_end >= ?", effective_from).order(:service_period_start).first
        if conflicting_charge
          period_str = conflicting_charge.service_period_start&.strftime("%B %Y") || conflicting_charge.charge_date.to_s
          return ServiceResult.failure(
            data: nil,
            error: "Rent for #{period_str} has already been charged. Void the affected rent charge before changing the rent term.",
            code: :conflict
          )
        end

        if previous_term
          if effective_from <= previous_term.effective_from
            return ServiceResult.failure(
              data: nil,
              error: "New rent term effective date must be after prior term start date (#{previous_term.effective_from})",
              code: :validation_error,
              field: :effective_from
            )
          end

          previous_end = previous_term.effective_until
          if previous_end.nil? || previous_end >= effective_from
            previous_term.update!(effective_until: effective_from - 1.day)
          end
        end

        resolved_due_day = due_day || previous_term&.due_day || 1

        # Kept before it saves, so a failure can hand back its errors.
        new_term = created = tenancy.rent_terms.new(
          amount_cents: amount_cents,
          effective_from: effective_from,
          effective_until: tenancy.termination_date,
          due_day: resolved_due_day,
          frequency: frequency,
          proration_method: effective_proration
        )
        created.save!

        if effective_from <= Date.current
          gen_result = RentCharges::GenerateThroughService.call(tenancy: tenancy, through: Date.current)
          unless gen_result.success?
            created.errors.add(:base, gen_result.failure.error)
            raise ActiveRecord::RecordInvalid, created
          end
        end

        created
      end

      ServiceResult.success({ rent_term: rent_term }) #$ data
    rescue ActiveRecord::RecordInvalid => e
      ServiceResult.failure(data: { rent_term: new_term }, error: e.record.errors.full_messages.to_sentence, code: :validation_error)
    end

    private

      attr_reader :tenancy, :amount_cents, :effective_from, :due_day, :frequency
  end
end
