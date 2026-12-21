module TenantPortal
  class BaseController < ApplicationController
    layout "tenant_portal"

    skip_before_action :resolve_current_entity
    skip_around_action :set_time_zone
    before_action :require_tenant_portal_access

    helper_method :tenant_tenancies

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
  end
end
