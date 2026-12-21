module RentCharges
  class GenerateService
    # through: when given, only rent segments already due on or before this
    # date are generated, so a mid-month rent change isn't charged early.
    def self.call(tenancy:, service_month:, through: nil)
      new(tenancy: tenancy, service_month: service_month, through: through).call
    end

    def initialize(tenancy:, service_month:, through: nil)
      @tenancy = tenancy
      @service_month = parse_month(service_month)
      @through = through
    end

    def call
      unless tenancy && tenancy.persisted?
        return ServiceResult.failure(error: "Tenancy must be a persisted record", code: :invalid_input)
      end

      unless service_month
        return ServiceResult.failure(error: "Service month must be a valid date", code: :invalid_input)
      end

      month_start = service_month.beginning_of_month
      month_end = service_month.end_of_month

      tenancy.with_lock do
        effective_start = tenancy.effective_billing_start_date
        overlapping_terms = tenancy.rent_terms
          .where("effective_from <= ?", month_end)
          .where("effective_until IS NULL OR effective_until >= ?", month_start)
          .order(:effective_from, :id)
          .to_a
        return ServiceResult.success(nil) if overlapping_terms.empty?

        generated_charges = [] # : Array[Charge]
        last_entry = nil # : JournalEntry?

        overlapping_terms.each do |term|
          service_period_start = [ month_start, effective_start, term.effective_from ].compact.max
          service_period_end = [ month_end, tenancy.termination_date || month_end, term.effective_until || month_end ].compact.min
          next if service_period_end < service_period_start

          term_due = term.due_date_for(service_month.year, service_month.month)
          due_on = [ term_due, service_period_start ].max
          next if through && due_on > through

          charge_date = due_on
          amount_cents = term.prorated_amount_cents(
            service_period_start,
            service_period_end,
            month_start: month_start,
            month_end: month_end
          )
          description = if !term.proration_none? && (service_period_start > month_start || service_period_end < month_end) && amount_cents != term.amount_cents
            "Prorated Rent - #{service_period_start.strftime('%b %-d')} to #{service_period_end.strftime('%b %-d, %Y')}"
          else
            "Rent - #{service_month.strftime('%B %Y')}"
          end

          existing_charge = tenancy.charges.where(
            charge_kind: "rent",
            service_period_start: service_period_start
          ).active.first

          if existing_charge
            if existing_charge.amount_cents == amount_cents &&
               existing_charge.due_on == due_on &&
               existing_charge.rent_term_id == term.id
              entry = existing_charge.journal_entries.find_by(event_type: "charge_posted")
              generated_charges << existing_charge
              last_entry = entry if entry
              next
            else
              return ServiceResult.failure(
                error: "Conflicting rent charge already exists for #{service_month.strftime('%B %Y')}",
                code: :conflict
              )
            end
          end

          res = Charges::CreateService.call(
            tenancy: tenancy,
            charge_kind: "rent",
            amount_cents: amount_cents,
            charge_date: charge_date,
            due_on: due_on,
            description: description,
            rent_term: term,
            service_period_start: service_period_start,
            service_period_end: service_period_end
          )
          return res unless res.success?

          generated_charges << res.value!.data[:charge]
          last_entry = res.value!.data[:journal_entry]
        end

        return ServiceResult.success(nil) if generated_charges.empty?

        ServiceResult.success(
          charge: generated_charges.last,
          charges: generated_charges,
          journal_entry: last_entry
        )
      end
    rescue ActiveRecord::RecordNotUnique
      existing_charge = tenancy.charges.where(
        charge_kind: "rent",
        service_period_start: [ month_start, tenancy.effective_billing_start_date ].compact.max
      ).active.first

      if existing_charge
        entry = existing_charge.journal_entries.find_by(event_type: "charge_posted")
        ServiceResult.success(charge: existing_charge, charges: [ existing_charge ], journal_entry: entry)
      else
        ServiceResult.failure(error: "Rent charge generation race occurred", code: :conflict)
      end
    end

    private

      attr_reader :tenancy, :service_month, :through

      def parse_month(val)
        return nil if val.blank?
        return val.to_date.beginning_of_month if val.is_a?(Date) || val.is_a?(Time)
        return nil unless val.to_s =~ /\d/

        Date.parse(val.to_s).beginning_of_month
      rescue ArgumentError, Date::Error
        nil
      end
  end
end
