class GenerateDueRentChargesJob < ApplicationJob
  include ActiveJob::Continuable

  queue_as :default

  # GenerationError is raised intentionally after all tenancies have been
  # attempted. Disabling resume_errors_after_advancing ensures it propagates
  # immediately instead of re-enqueuing a job whose step has already completed.
  self.resume_errors_after_advancing = false

  class GenerationError < StandardError; end

  def perform(as_of = nil)
    if as_of.present?
      through_date = as_of.to_date
      step :generate_for_date, start: 0 do |step|
        cursor = step.cursor # : Integer
        Tenancy.where("commencement_date <= ?", through_date).find_each(start: cursor) do |tenancy|
          generate_for_tenancy(tenancy, through_date)
          step.advance! from: tenancy.id
        end
      end
    else
      step :generate_for_entities, start: [ 0, 0 ] do |step|
        cursor = step.cursor # : [ Integer, Integer ]
        entity_cursor, tenancy_cursor = cursor
        Entity.where.associated(:memberships).distinct.find_each(start: entity_cursor) do |entity|
          start_tenancy_id = entity.id == entity_cursor ? tenancy_cursor : 0
          tz = entity.timezone.presence || "UTC"
          Time.use_zone(tz) do
            through_date = Date.current
            entity.tenancies.where("tenancies.commencement_date <= ?", through_date).find_each(start: start_tenancy_id) do |tenancy|
              generate_for_tenancy(tenancy, through_date)
              step.set! [ entity.id, tenancy.id + 1 ]
            end
          end
          step.set! [ entity.id + 1, 0 ]
        end
      end
    end

    if failures.any?
      raise GenerationError, "Failed to generate rent charges for #{failures.size} tenancies:\n#{failures.join("\n")}"
    end
  end

  def serialize
    super.merge("failures" => failures)
  end

  def deserialize(job_data)
    super
    raw_failures = job_data["failures"]
    @failures = raw_failures.is_a?(Array) ? raw_failures.map(&:to_s) : []
  end

  private

    def failures
      @failures ||= []
    end

    def generate_for_tenancy(tenancy, through_date)
      result = RentCharges::GenerateThroughService.call(tenancy: tenancy, through: through_date)
      if result.failure?
        error_msg = "Tenancy ##{tenancy.id}: [#{result.failure.code}] #{result.failure.error}"
        Rails.logger.error("[GenerateDueRentChargesJob] #{error_msg}")
        failures << error_msg
      end
    end
end
