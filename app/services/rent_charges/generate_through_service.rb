module RentCharges
  class GenerateThroughService
    def self.call(tenancy:, through: nil)
      new(tenancy: tenancy, through: through).call
    end

    def initialize(tenancy:, through: nil)
      @tenancy = tenancy
      @through = parse_date(through) || Date.current
    end

    def call
      unless tenancy && tenancy.persisted?
        return ServiceResult.failure(error: "Tenancy must be a persisted record", code: :invalid_input)
      end

      starts_on = tenancy.effective_billing_start_date
      empty_charges = [] # : Array[Charge]
      return ServiceResult.success(charges: empty_charges) if starts_on.nil? || starts_on > through

      current_month = starts_on.beginning_of_month
      end_month = through.beginning_of_month
      generated_charges = [] # : Array[Charge]

      while current_month <= end_month
        month_end = current_month.end_of_month
        terms = tenancy.rent_terms
          .where("effective_from <= ?", month_end)
          .where("effective_until IS NULL OR effective_until >= ?", current_month)
          .order(:effective_from, :id)

        due_for_month = terms.any? do |term|
          service_period_start = [ current_month, starts_on, term.effective_from ].compact.max
          service_period_end = [ month_end, tenancy.termination_date || month_end, term.effective_until || month_end ].compact.min
          next false if service_period_end < service_period_start

          term_due = term.due_date_for(current_month.year, current_month.month)
          due_on = [ term_due, service_period_start ].max
          due_on <= through
        end

        if due_for_month
          result = RentCharges::GenerateService.call(
            tenancy: tenancy,
            service_month: current_month,
            through: through
          )

          if result.success?
            data = result.value!.data
            batch = data ? (data[:charges] || [ data[:charge] ].compact) : empty_charges
            generated_charges.concat(batch)
          else
            return result
          end
        end

        current_month = current_month.next_month.beginning_of_month
      end

      ServiceResult.success(charges: generated_charges)
    end

    private

      attr_reader :tenancy, :through

      def parse_date(val)
        return nil if val.blank?
        return val.to_date if val.respond_to?(:to_date)

        Date.parse(val.to_s)
      rescue ArgumentError, Date::Error
        nil
      end
  end
end
