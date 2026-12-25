module TenantPortal
  class TenanciesController < BaseController
    before_action :set_tenancy, only: %i[show statement]
    around_action :set_time_zone, only: %i[show statement]

    def index
      @tenancies = visible_tenancies
      if @tenancies.size == 1
        return redirect_to tenant_tenancy_path(@tenancies.first)
      end

      @balances = {} # : Hash[Integer, Integer]
      @tenancies.group_by { |tenancy| latest_visible_date(tenancy) }.each do |as_of, group|
        @balances.merge!(Accounting::TenancyBalancesQuery.call(tenancies: group, as_of: as_of))
      end
      @ended_on = @tenancies.index_with { |tenancy| latest_visible_date(tenancy) }
                            .select { |tenancy, as_of| as_of && as_of < local_date_for(tenancy) }
    end

    def show
      @current_rent_term = @tenancy.primary_rent_term(@as_of)
      @balance_cents = Accounting::TenancyBalanceQuery.balance_cents_as_of(tenancy: @tenancy, as_of: @as_of)
      @security_deposit = @tenancy.security_deposit
      @security_deposit_held_cents = Accounting::SecurityDepositBalanceQuery.call(tenancy: @tenancy, as_of: @as_of)
      @deposit_transactions = if (dep = @security_deposit)
        dep.transactions.active.order(occurred_on: :desc, id: :desc).select { |tx| @periods.cover?(tx.occurred_on) }
      else
        []
      end
      @recent_activity_rows = Accounting::RecentTenantReceivableActivityQuery.call(
        tenancy: @tenancy,
        limit: 5,
        as_of: @as_of,
        periods: @periods.periods
      )
      @receipts = @tenancy.receipts.active.includes(:payer_party).order(received_on: :desc, id: :desc)
                          .select { |receipt| @periods.cover?(receipt.received_on) }
    end

    def statement
      @date_range = visible_date_range

      @statement = Accounting::TenantReceivableActivityQuery.call(
        tenancy: @tenancy,
        date_range: @date_range
      )
      @statement = @statement.with(rows: @statement.rows.select { |row| @periods.cover?(row.occurred_on) })
      @statement_years = statement_years

      respond_to do |format|
        format.html
        format.pdf do
          unless statement_export_blocked?
            pdf_data = ::Tenancies::StatementPdfService.call(
              tenancy: @tenancy,
              date_range: @date_range,
              statement: @statement,
              names_as_of: @as_of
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
              statement: @statement,
              names_as_of: @as_of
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

      def set_tenancy
        set_visible_tenancy(params.expect(:id))
      end

      # The requested period, cut down to the days the user was a tenant.
      def visible_date_range
        requested = if params.values_at(:year, :from, :through).all?(&:blank?)
          Accounting::DateRange.new(year: last_statement_year)
        else
          Accounting::DateRange.parse(params)
        end
        return requested unless requested.valid?

        visible = @periods.clamp(requested)
        requested.errors << "Statements only cover the dates you were a tenant" unless visible
        visible || requested
      end

      # Leaves out years when the property had activity and this tenancy had none.
      def statement_years
        own_years = first_statement_year..last_statement_year
        Accounting::ActiveYearsQuery.call(property: @tenancy.property, additional_years: [ @date_range.year ].compact)
                                    .select { |year| own_years.cover?(year) || year == @date_range.year }
                                    .select { |year| @periods.clamp(Accounting::DateRange.new(year: year)) }
      end

      def first_statement_year
        earliest = [
          @tenancy.charges.minimum(:charge_date),
          @tenancy.receipts.minimum(:received_on),
          @tenancy.security_deposit&.transactions&.minimum(:occurred_on)
        ].compact.min # : Date?
        [ @tenancy.commencement_date, earliest ].compact.min.year
      end

      # Returns the year a statement opens on. For a lease that has ended,
      # that is the year of its last activity.
      def last_statement_year
        ended_on = @tenancy.termination_date
        return @as_of.year unless ended_on && ended_on < @as_of

        latest = [
          @tenancy.charges.maximum(:charge_date),
          @tenancy.receipts.maximum(:received_on),
          @tenancy.security_deposit&.transactions&.maximum(:occurred_on)
        ].compact.max # : Date?
        [ [ ended_on, latest ].compact.max, @as_of ].min.year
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
