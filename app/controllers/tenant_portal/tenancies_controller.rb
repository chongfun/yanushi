module TenantPortal
  class TenanciesController < BaseController
    before_action :set_tenancy, only: %i[show statement]
    around_action :set_time_zone, only: %i[show statement]

    def index
      @tenancies = tenant_tenancies.to_a
      if @tenancies.size == 1
        return redirect_to tenant_tenancy_path(@tenancies.first)
      end

      @balances = {} # : Hash[Integer, Integer]
      @tenancies.group_by { |tenancy| local_date_for(tenancy) }.each do |local_date, group|
        @balances.merge!(Accounting::TenancyBalancesQuery.call(tenancies: group, as_of: local_date))
      end
    end

    def show
      @current_rent_term = @tenancy.primary_rent_term
      @balance_cents = Accounting::TenancyBalanceQuery.balance_cents_as_of(tenancy: @tenancy, as_of: Date.current)
      @security_deposit = @tenancy.security_deposit
      @security_deposit_held_cents = Accounting::SecurityDepositBalanceQuery.call(tenancy: @tenancy, as_of: Date.current)
      @deposit_transactions = if (dep = @security_deposit)
        dep.transactions.active.order(occurred_on: :desc, id: :desc).to_a
      else
        []
      end
      @recent_activity_rows = Accounting::RecentTenantReceivableActivityQuery.call(
        tenancy: @tenancy,
        limit: 5,
        as_of: Date.current
      )
      @receipts = @tenancy.receipts.active.includes(:payer_party).order(received_on: :desc, id: :desc).to_a
    end

    def statement
      @date_range = Accounting::DateRange.parse(params)
      unless @date_range.valid?
        flash.now[:alert] = @date_range.errors.to_sentence
      end

      @statement = Accounting::TenantReceivableActivityQuery.call(
        tenancy: @tenancy,
        date_range: @date_range
      )

      respond_to do |format|
        format.html
        format.pdf do
          unless statement_export_blocked?
            pdf_data = ::Tenancies::StatementPdfService.call(
              tenancy: @tenancy,
              date_range: @date_range,
              statement: @statement
            )
            send_data pdf_data,
                      filename: statement_export_filename("pdf"),
                      type: "application/pdf",
                      disposition: "attachment"
          end
        end
        format.csv do
          unless statement_export_blocked?
            csv_data = ::Tenancies::StatementCsvService.call(
              tenancy: @tenancy,
              date_range: @date_range,
              statement: @statement
            )
            send_data csv_data,
                      filename: statement_export_filename("csv"),
                      type: "text/csv",
                      disposition: "attachment"
          end
        end
      end
    end

    private

      def current_tenancy
        @tenancy
      end

      def local_date_for(tenancy)
        zone = ActiveSupport::TimeZone[tenancy.accounting_entity&.timezone.to_s] || Time.zone
        zone.today
      end

      def set_tenancy
        @tenancy = tenant_tenancies.find(params.expect(:id))
      end

      def statement_export_blocked?
        return false if @date_range.valid?

        redirect_to statement_tenant_tenancy_path(@tenancy, from: params[:from], through: params[:through], year: params[:year]),
                    alert: @date_range.errors.to_sentence
        true
      end

      def statement_export_filename(extension)
        period = if (year = @date_range.year)
          year.to_s
        else
          from = @date_range.from
          through = @date_range.through || Date.current
          [ from ? from.iso8601 : "opening", through.iso8601 ].join("-to-")
        end

        "statement-#{@tenancy.rentable_unit.display_name.parameterize}-#{period}.#{extension}"
      end
  end
end
