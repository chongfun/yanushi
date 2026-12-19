class GenerateDueRentChargesJob < ApplicationJob
  queue_as :default

  class GenerationError < StandardError; end

  def perform(as_of = nil)
    failures = [] # : Array[String]

    if as_of.present?
      through_date = as_of.to_date
      Tenancy.where("commencement_date <= ?", through_date).find_each do |tenancy|
        generate_for_tenancy(tenancy, through_date, failures)
      end
    else
      Entity.where.associated(:memberships).distinct.find_each do |entity|
        tz = entity.timezone.presence || "UTC"
        Time.use_zone(tz) do
          through_date = Date.current
          entity.tenancies.where("tenancies.commencement_date <= ?", through_date).find_each do |tenancy|
            generate_for_tenancy(tenancy, through_date, failures)
          end
        end
      end
    end

    if failures.any?
      raise GenerationError, "Failed to generate rent charges for #{failures.size} tenancies:\n#{failures.join("\n")}"
    end
  end

  private

    def generate_for_tenancy(tenancy, through_date, failures)
      result = RentCharges::GenerateThroughService.call(tenancy: tenancy, through: through_date)
      if result.failure?
        error_msg = "Tenancy ##{tenancy.id}: [#{result.failure.code}] #{result.failure.error}"
        Rails.logger.error("[GenerateDueRentChargesJob] #{error_msg}")
        failures << error_msg
      end
    end
end
