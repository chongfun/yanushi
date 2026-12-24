module Tenancies
  class CreateService
    def self.call(entity:, tenancy_params: nil, participants: nil, initial_rent: nil, params: nil)
      p = (tenancy_params || params || {}).to_h.symbolize_keys
      parts = participants || p.delete(:participants) || p.delete(:party_ids) || [] # : Array[participant | form_attributes | Integer | String]
      rent = (initial_rent || p.delete(:rent_term) || p.delete(:initial_rent) || {}).to_h.symbolize_keys # : initial_rent

      if p[:rent_amount].present? && rent[:amount_cents].blank?
        dollars = BigDecimal(p.delete(:rent_amount).to_s)
        rent[:amount_cents] = (dollars * 100).round
      end
      if p[:due_day].present? && rent[:due_day].blank?
        rent[:due_day] = p.delete(:due_day).to_i
      end
      if p[:frequency].present? && rent[:frequency].blank?
        rent[:frequency] = p.delete(:frequency).to_s
      end
      if p[:proration_method].present? && rent[:proration_method].blank?
        rent[:proration_method] = p.delete(:proration_method).to_s
      end

      participants = parts.filter_map do |part|
        case part
        when Integer, String then { party_id: part.to_i, role: "tenant" } if part.present?
        else part.to_h.symbolize_keys
        end
      end # : Array[participant]
      new(entity: entity, tenancy_params: p, participants: participants, initial_rent: rent).call
    end

    def initialize(entity:, tenancy_params:, participants:, initial_rent:)
      @entity = entity
      @tenancy_params = tenancy_params
      @participants = participants
      @initial_rent = initial_rent
    end

    def call
      rentable_unit_id = tenancy_params[:rentable_unit_id]
      unit = entity.rentable_units.where(active: true).find_by(id: rentable_unit_id)
      unless unit
        return ServiceResult.failure(
          data: nil,
          error: "Active rentable unit not found or not owned by entity",
          code: :not_found
        )
      end

      tenancy = unit.tenancies.new(tenancy_params)

      has_tenant_role = participants.any? { |p| p[:role].to_s == "tenant" }

      unless has_tenant_role
        tenancy.errors.add(:base, "At least one tenant participant is required")
        return ServiceResult.failure(
          data: { tenancy: tenancy },
          error: "At least one tenant participant is required",
          code: :validation_error
        )
      end

      created_rent_term = Tenancy.transaction do
        unit.lock!
        tenancy.save!

        participants.each do |p|
          party_id = p[:party_id] || p[:party]&.id
          party = entity.parties.find_by(id: party_id)
          unless party
            raise ActiveRecord::RecordNotFound, "Party #{party_id} not found or not owned by entity"
          end

          effective_from = p[:effective_from] || tenancy.commencement_date
          effective_until = p[:effective_until] || tenancy.termination_date

          tenancy.tenancy_parties.create!(
            party: party,
            role: p[:role],
            effective_from: effective_from,
            effective_until: effective_until
          )
        end

        unless tenancy.continuous_tenant_coverage?
          tenancy.errors.add(:base, "Tenancy must maintain continuous tenant coverage throughout its duration")
          raise ActiveRecord::RecordInvalid, tenancy
        end

        amount_cents = initial_rent[:amount_cents]
        due_day = initial_rent[:due_day] || 1
        frequency = initial_rent[:frequency] || "monthly"
        proration_method = initial_rent[:proration_method] || "none"
        effective_from = initial_rent[:effective_from] || tenancy.commencement_date
        effective_until = initial_rent[:effective_until] || tenancy.termination_date

        rent_term = tenancy.rent_terms.create!(
          amount_cents: amount_cents,
          due_day: due_day,
          frequency: frequency,
          proration_method: proration_method,
          effective_from: effective_from,
          effective_until: effective_until
        )

        billing_start = tenancy.effective_billing_start_date
        if billing_start && billing_start <= Date.current
          gen_result = RentCharges::GenerateThroughService.call(tenancy: tenancy, through: Date.current)
          unless gen_result.success?
            tenancy.errors.add(:base, gen_result.failure.error)
            raise ActiveRecord::RecordInvalid, tenancy
          end
        end

        rent_term
      end

      ServiceResult.success({ tenancy: tenancy, rent_term: created_rent_term }) #$ data
    rescue ActiveRecord::RecordInvalid => e
      refused = tenancy # : Tenancy
      failed_record = e.record || refused
      term_obj = failed_record.is_a?(RentTerm) ? failed_record : nil
      # The form shows the tenancy's errors, so a refused rent term or tenant has to leave its reason there.
      unless failed_record.equal?(refused)
        failed_record.errors.group_by_attribute.each_value { |errors| refused.errors.add(:base, errors.first.full_message) }
      end
      ServiceResult.failure(data: { tenancy: refused, rent_term: term_obj }, error: refused.errors.full_messages.to_sentence, code: :validation_error)
    rescue ActiveRecord::RecordNotFound => e
      ServiceResult.failure(data: { tenancy: tenancy }, error: e.message, code: :not_found)
    end

    private

      attr_reader :entity, :tenancy_params, :participants, :initial_rent
  end
end
