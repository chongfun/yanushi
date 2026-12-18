class ChargeWaiversController < ApplicationController
  before_action :set_charge

  def create
    result = ChargeWaivers::CreateService.call(
      charge: @charge,
      amount: waiver_params[:amount],
      occurred_on: waiver_params[:occurred_on],
      memo: waiver_params[:memo]
    )

    if result.success?
      waiver = result.value!.data[:waiver]
      redirect_to charge_path(@charge), notice: "Forgave #{helpers.format_money_cents(waiver.amount_cents)} of this charge.", status: :see_other
    else
      # Re-render the charge page with what was typed and the reason beside
      # the form, the same way the security deposit actions do.
      @tenancy = @charge.tenancy
      @waiver_error = result.failure.error
      @waiver_values = waiver_params
      render "charges/show", status: :unprocessable_content
    end
  end

  def void
    waiver = @charge.waivers.find(params.expect(:id))
    result = ChargeWaivers::VoidService.call(waiver: waiver, reason: params[:reason].presence)

    if result.success?
      redirect_to charge_path(@charge), notice: "Forgiveness voided. That amount is owed again.", status: :see_other
    else
      redirect_to charge_path(@charge), alert: "Could not void forgiveness: #{result.failure.error}", status: :see_other
    end
  end

  private

    def set_charge
      @charge = authenticated_user.charges.find(params.expect(:charge_id))
    end

    def waiver_params
      raw = params[:waiver]
      raw.is_a?(ActionController::Parameters) ? raw.permit(:amount, :occurred_on, :memo) : ActionController::Parameters.new
    end
end
