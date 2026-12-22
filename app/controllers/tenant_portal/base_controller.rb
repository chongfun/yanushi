module TenantPortal
  class BaseController < ApplicationController
    layout "tenant_portal"

    skip_before_action :resolve_current_entity
    skip_around_action :set_time_zone
    before_action :require_tenant_portal_access

    helper_method :visible_tenancies

    private

      def default_url_options
        {}
      end

      def current_tenancy
        nil
      end

      def set_time_zone(&block)
        tz = current_tenancy&.accounting_entity&.timezone.presence
        if tz && ActiveSupport::TimeZone[tz]
          Time.use_zone(tz, &block)
        else
          yield
        end
      end

      def require_tenant_portal_access
        return if authenticated_user.tenant_portal_access?

        redirect_to root_path, alert: "Tenant portal access is required.", status: :see_other
      end

      def tenant_tenancies
        @tenant_tenancies ||= authenticated_user.accessible_tenant_tenancies
                                                .includes({ rentable_unit: { property: :entity } }, { tenancy_parties: :party }, :rent_terms, :security_deposit)
                                                .order(commencement_date: :desc, id: :desc)
      end

      # Leaves out tenancies the user joins at a later date.
      def visible_tenancies
        @visible_tenancies ||= tenant_tenancies.to_a.select { |tenancy| latest_visible_date(tenancy) }
      end

      def set_visible_tenancy(id)
        @tenancy = tenant_tenancies.find(id)
        @periods = participation_periods(@tenancy)
        @today = local_date_for(@tenancy)
        @as_of = latest_visible_date(@tenancy) || raise(ActiveRecord::RecordNotFound)
      end

      # Today, or the last day the user was a tenant if they have left.
      def latest_visible_date(tenancy)
        participation_periods(tenancy).latest_on_or_before(local_date_for(tenancy))
      end

      def participation_periods(tenancy)
        ParticipationPeriods.new(tenancy: tenancy, party_ids: portal_party_ids)
      end

      def portal_party_ids
        @portal_party_ids ||= authenticated_user.active_tenant_portal_accesses.pluck(:party_id)
      end

      def local_date_for(tenancy)
        zone = ActiveSupport::TimeZone[tenancy.accounting_entity&.timezone.to_s] || Time.zone
        zone.today
      end
  end
end
