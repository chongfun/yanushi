class AccountingPeriodsController < ApplicationController
  def close
    result = Accounting::ClosePeriodService.call(
      entity: current_entity,
      closed_through: period_params[:closed_through],
      performed_by: authenticated_user,
      reason: period_params[:reason]
    )

    if result.success?
      redirect_to after_period_path,
                  notice: "Accounting period closed through #{current_entity.reload.books_closed_through}.",
                  status: :see_other
    else
      redirect_to after_period_path, alert: result.failure.error, status: :see_other
    end
  end

  def reopen
    result = Accounting::ReopenPeriodService.call(
      entity: current_entity,
      closed_through: period_params[:closed_through],
      performed_by: authenticated_user,
      reason: period_params[:reason]
    )

    if result.success?
      updated_date = current_entity.reload.books_closed_through
      notice = if updated_date
        "Accounting period reopened; books now closed through #{updated_date}."
      else
        "Accounting period reopened cleanly; all dates are now open."
      end
      redirect_to after_period_path, notice: notice, status: :see_other
    else
      redirect_to after_period_path, alert: result.failure.error, status: :see_other
    end
  end

  private

    def period_params
      params.fetch(:accounting_period, {}).permit(:closed_through, :reason)
    end

    def after_period_path
      if params[:return_to] == "reports"
        year = TaxReporting::TaxYear.parse(params[:year], default: Date.current.year - 1)&.to_i || (Date.current.year - 1)
        reports_path(year: year)
      else
        settings_path
      end
    end
end
