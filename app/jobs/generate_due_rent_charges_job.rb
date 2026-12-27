class GenerateDueRentChargesJob < ApplicationJob
  include ActiveJob::Continuable

  queue_as :default

  # GenerationError is raised intentionally after all tenancies have been
  # attempted. Disabling resume_errors_after_advancing ensures it propagates
  # immediately instead of re-enqueuing a job whose step has already completed.
  # Trade-off: unexpected StandardErrors mid-sweep will not auto-save the cursor,
  # which is acceptable because charge generation is idempotent and runs hourly.
  self.resume_errors_after_advancing = false

  class GenerationError < StandardError; end

  def perform(as_of = nil)
    if as_of.present?
      through_date = as_of.to_date
      step :generate_for_date, start: 0 do |step|
        generate_for_date(through_date, step)
      end
    else
      step :generate_for_entities, start: [ 0, 0 ] do |step|
        generate_for_entities(step)
      end
    end

    recheck_carried_failures(as_of)

    if failures.any?
      raise GenerationError, "Failed to generate rent charges for #{failures.size} tenancies:\n#{failures.join("\n")}"
    end
  end

  def serialize
    super.merge("failed_tenancy_ids" => (carried_failed_tenancy_ids | run_failed_tenancy_ids))
  end

  def deserialize(job_data)
    super
    raw_ids = job_data["failed_tenancy_ids"]
    @carried_failed_tenancy_ids = raw_ids.is_a?(Array) ? raw_ids.filter_map { |id| id.is_a?(Integer) ? id : nil } : []
    @run_failed_tenancy_ids = []
    @failures = []
  end

  private

    def failures
      @failures ||= []
    end

    def carried_failed_tenancy_ids
      @carried_failed_tenancy_ids ||= []
    end

    def run_failed_tenancy_ids
      @run_failed_tenancy_ids ||= []
    end

    def generate_for_date(through_date, step)
      cursor = step.cursor # : Integer
      Tenancy.where("commencement_date <= ?", through_date).find_each(start: cursor) do |tenancy|
        generate_for_tenancy(tenancy, through_date)
        step.advance! from: tenancy.id
      end
    end

    def generate_for_entities(step)
      cursor = step.cursor # : [ Integer, Integer ]
      entity_cursor, tenancy_cursor = cursor

      Entity.where.associated(:memberships).distinct.find_each(start: entity_cursor) do |entity|
        start_tenancy_id = entity.id == entity_cursor ? tenancy_cursor : 0
        generate_for_entity(entity, start_tenancy_id: start_tenancy_id, step: step)
        step.set! [ entity.id + 1, 0 ]
      end
    end

    def generate_for_entity(entity, start_tenancy_id: 0, step: nil, tenancy_ids: nil)
      tz = entity.timezone.presence || "UTC"
      Time.use_zone(tz) do
        through_date = Date.current
        scope = entity.tenancies.where("tenancies.commencement_date <= ?", through_date)
        scope = scope.where(id: tenancy_ids) if tenancy_ids

        scope.find_each(start: start_tenancy_id) do |tenancy|
          generate_for_tenancy(tenancy, through_date)
          step&.set!([ entity.id, tenancy.id + 1 ])
        end
      end
    end

    def recheck_carried_failures(as_of)
      return if carried_failed_tenancy_ids.empty?

      if as_of.present?
        through_date = as_of.to_date
        Tenancy.where(id: carried_failed_tenancy_ids)
               .where("commencement_date <= ?", through_date)
               .find_each do |tenancy|
          generate_for_tenancy(tenancy, through_date)
        end
      else
        Entity.where.associated(:memberships).distinct
              .joins(:tenancies)
              .where(tenancies: { id: carried_failed_tenancy_ids })
              .find_each do |entity|
          generate_for_entity(entity, tenancy_ids: carried_failed_tenancy_ids)
        end
      end
    end

    def generate_for_tenancy(tenancy, through_date)
      result = RentCharges::GenerateThroughService.call(tenancy: tenancy, through: through_date)
      if result.failure?
        error_msg = "Tenancy ##{tenancy.id}: [#{result.failure.code}] #{result.failure.error}"
        Rails.logger.error("[GenerateDueRentChargesJob] #{error_msg}")
        failures << error_msg
        run_failed_tenancy_ids << tenancy.id
      end
    end
end
