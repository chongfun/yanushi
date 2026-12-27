class ReportsController < ApplicationController
  def show
    previous_year = Date.current.year - 1
    tax_year_obj = TaxReporting::TaxYear.parse(params[:year], default: previous_year) || TaxReporting::TaxYear.new(previous_year)
    @year = tax_year_obj.to_i
    @active_years = Accounting::ActiveYearsQuery.call(entity: current_entity, additional_years: [ @year, previous_year, Date.current.year ])
    @statuses = Reports::ScheduleEStatusesQuery.call(entity: current_entity, tax_year: @year)
    @needs_work_statuses, @ready_statuses = @statuses.partition(&:needs_work?)
    @pdf_available = ScheduleEGenerator.template_available?(@year)
  end

  def schedule_e_pdf
    previous_year = Date.current.year - 1
    tax_year_obj = TaxReporting::TaxYear.parse(params[:year], default: previous_year)
    unless tax_year_obj
      redirect_to reports_path(year: previous_year), alert: "Invalid tax year '#{params[:year]}'."
      return
    end

    year = tax_year_obj.to_i
    statuses = Reports::ScheduleEStatusesQuery.call(entity: current_entity, tax_year: year)

    if statuses.empty?
      redirect_to reports_path(year: year), alert: "Add at least one property before exporting a portfolio Schedule E PDF."
      return
    end

    if statuses.any? { |s| s.needs_work? }
      redirect_to reports_path(year: year), alert: "All properties must be ready for #{year} before downloading the portfolio Schedule E PDF."
      return
    end

    pdf_data = ScheduleEGenerator.for_portfolio(current_entity, year).call
    response.headers["Cache-Control"] = "private, no-store"
    send_data pdf_data,
              filename: "Schedule_E_Portfolio_#{year}.pdf",
              type: "application/pdf",
              disposition: "attachment"
  rescue ScheduleEGenerator::TemplateMissingError, ScheduleEGenerator::TaxProfileRequiredError, ScheduleEGenerator::TaxReviewRequiredError => e
    redirect_to reports_path(year: year), alert: e.message
  end
end
