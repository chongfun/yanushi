module ImportedTransactions
  class FormDataQuery
    Result = Struct.new(
      :parties,
      :tenancies,
      :properties,
      :rentable_units,
      :financial_accounts,
      :party_tenancies_map,
      :tenancy_parties_map,
      keyword_init: true
    )

    def initialize(entity:)
      @entity = entity
    end

    def call
      parties = entity.parties.includes(:party_aliases).order(:display_name)
      tenancies = entity.tenancies.includes(:property, :rentable_unit).distinct
      properties = entity.properties.order(:address)
      rentable_units = entity.rentable_units.includes(:property).order(:property_id, :unit_identifier)
      financial_accounts = entity.accounts.financial.active.order(:name)
      p_t_map = party_tenancies_map
      t_p_map = tenancy_parties_map

      Result.new(
        parties: parties,
        tenancies: tenancies,
        properties: properties,
        rentable_units: rentable_units,
        financial_accounts: financial_accounts,
        party_tenancies_map: p_t_map,
        tenancy_parties_map: t_p_map
      )
    end

    private

      attr_reader :entity

      def party_tenancies_map
        map = Hash.new { |hash, key| hash[key] = [] } # : Hash[Integer, Array[Integer]]
        TenancyParty.joins(:party).where(parties: { entity_id: entity.id }).pluck(:party_id, :tenancy_id).each do |party_id, tenancy_id|
          map[party_id] << tenancy_id
        end
        map
      end

      def tenancy_parties_map
        map = Hash.new { |hash, key| hash[key] = [] } # : Hash[Integer, Array[Integer]]
        TenancyParty.joins(tenancy: { rentable_unit: :property }).where(properties: { entity_id: entity.id }).pluck(:tenancy_id, :party_id).each do |tenancy_id, party_id|
          map[tenancy_id] << party_id
        end
        map
      end
  end
end
