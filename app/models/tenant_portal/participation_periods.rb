module TenantPortal
  # The dates of a tenancy's account that a portal user may see: the periods
  # when one of their parties held the tenant role.
  #
  # Someone there from the start or through the end of the tenancy is not cut
  # off at that edge. Deposits paid before move-in, and final payments and
  # refunds after move-out, belong to the tenants who were there.
  class ParticipationPeriods
    def initialize(tenancy:, party_ids:)
      participations = tenancy.tenancy_parties.select { |tp| tp.tenant? && party_ids.include?(tp.party_id) }
      @periods = participations.map { |tp| period_for(tenancy, tp) }
    end

    def cover?(date)
      periods.any? { |period| period.cover?(date) }
    end

    def latest_on_or_before(date)
      periods.filter_map do |period|
        starts_on = period.begin
        next if starts_on && starts_on > date

        [ period.end, date ].compact.min
      end.max
    end

    # The part of the range the user may see, or nil when there is none. Both
    # ends of the result are visible days, but a gap between two periods can
    # still fall inside it, so rows need a cover? check as well.
    def clamp(date_range)
      through = latest_on_or_before(date_range.through || Date.current)
      return nil unless through

      requested_from = date_range.from
      from = requested_from ? earliest_on_or_after(requested_from) : first_day
      return nil if requested_from && from.nil?
      return nil if from && from > through
      return date_range if from == requested_from && through == date_range.through

      Accounting::DateRange.new(from: from, through: through)
    end

    private

      attr_reader :periods

      def period_for(tenancy, participation)
        starts_on = participation.effective_from
        ends_on = participation.effective_until
        starts_on = nil if starts_on && starts_on <= tenancy.commencement_date
        ends_on = nil if ends_on && ends_on == tenancy.termination_date

        Range.new(starts_on, ends_on)
      end

      def earliest_on_or_after(date)
        periods.filter_map do |period|
          ends_on = period.end
          next if ends_on && ends_on < date

          [ period.begin, date ].compact.max
        end.min
      end

      # nil when a period has no lower bound.
      def first_day
        starts = periods.map(&:begin)
        starts.include?(nil) ? nil : starts.compact.min
      end
  end
end
