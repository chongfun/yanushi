module Reports
  class ScheduleEStatusesQuery
    # States that still require action from the owner, in the order the Reports
    # landing should surface them (PRD 13.1: which properties require work).
    NEEDS_WORK_STATES = [ :needs_profile, :needs_review ].freeze

    # Sort weight per state; unknown states sort last.
    STATE_ORDER = { needs_profile: 0, needs_review: 1, ready: 2 }.freeze

    class ScheduleEStatus < Data.define(
      :property,
      :state,
      :unresolved_review_count,
      :net_income_cents
    )
      def needs_work?
        NEEDS_WORK_STATES.include?(state)
      end
    end

    def self.call(entity:, tax_year:)
      new(entity: entity, tax_year: tax_year).call
    end

    # Calculates Schedule E readiness status for a property
    def self.status_for(property:, tax_year:)
      return nil unless property

      schedule_e_result = TaxReporting::ScheduleEQuery.call(property: property, tax_year: tax_year)
      build_status(property: property, schedule_e_result: schedule_e_result)
    end

    def self.build_status(property:, schedule_e_result:)
      if schedule_e_result.tax_profile.blank?
        ScheduleEStatus.new(
          property: property,
          state: :needs_profile,
          unresolved_review_count: 0,
          net_income_cents: 0
        )
      elsif schedule_e_result.has_unresolved_reviews?
        ScheduleEStatus.new(
          property: property,
          state: :needs_review,
          unresolved_review_count: schedule_e_result.unresolved_review_items.size,
          net_income_cents: schedule_e_result.net_income_cents
        )
      else
        ScheduleEStatus.new(
          property: property,
          state: :ready,
          unresolved_review_count: 0,
          net_income_cents: schedule_e_result.net_income_cents
        )
      end
    end

    def initialize(entity:, tax_year:)
      @entity = entity
      @tax_year = tax_year.to_i
    end

    def call
      ent = entity
      return [] unless ent

      properties = ent.properties.order(:address).to_a
      return [] if properties.empty?

      property_ids = properties.map(&:id)
      profiles_by_property_id = PropertyTaxProfile
        .where(property_id: property_ids, tax_year: tax_year)
        .index_by(&:property_id)

      configured_property_ids = profiles_by_property_id.keys
      if configured_property_ids.any?
        resolutions_by_property_id = PropertyTaxReviewResolution
          .where(property_id: configured_property_ids)
          .group_by(&:property_id)
          .transform_values { |rows| rows.index_by(&:journal_entry_id) }

        postings_by_property_id = load_batch_postings(configured_property_ids)
      else
        resolutions_by_property_id = {} # : Hash[Integer, Hash[Integer, PropertyTaxReviewResolution]]
        postings_by_property_id = {} # : Hash[Integer, Array[Posting]]
      end

      empty_resolutions = {} # : Hash[Integer, PropertyTaxReviewResolution]
      empty_postings = [] # : Array[Posting]

      statuses = properties.map do |property|
        profile = profiles_by_property_id[property.id]
        if profile
          schedule_e_result = TaxReporting::ScheduleEQuery.call(
            property: property,
            tax_year: tax_year,
            preloaded_tax_profile: profile,
            preloaded_resolutions: resolutions_by_property_id.fetch(property.id, empty_resolutions),
            preloaded_postings: postings_by_property_id.fetch(property.id, empty_postings)
          )
          self.class.build_status(property: property, schedule_e_result: schedule_e_result)
        else
          ScheduleEStatus.new(
            property: property,
            state: :needs_profile,
            unresolved_review_count: 0,
            net_income_cents: 0
          )
        end
      end

      # Work first, then ready; address is the tiebreak inside each group.
      statuses.sort_by do |status|
        [ STATE_ORDER.fetch(status.state, STATE_ORDER.size), status.property.address ]
      end
    end

    private

      attr_reader :entity, :tax_year

      def load_batch_postings(property_ids)
        start_date = Date.new(tax_year, 1, 1)
        end_date = Date.new(tax_year, 12, 31)

        Posting
          .where(property_id: property_ids)
          .joins(:journal_entry)
          .where(journal_entries: { occurred_on: start_date..end_date })
          .includes(
            :account,
            :party,
            :property,
            :rentable_unit,
            { tenancy: :parties },
            journal_entry: [
              :source,
              :reversal,
              { postings: [ :account, :rentable_unit, { tenancy: :rentable_unit } ] },
              reversal_of: [ :source, :reversal, { postings: [ :account, :rentable_unit, { tenancy: :rentable_unit } ] } ]
            ]
          )
          .order("journal_entries.occurred_on ASC, journal_entries.id ASC, postings.id ASC")
          .group_by(&:property_id)
      end
  end
end
