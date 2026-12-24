class ExpenseReimbursementsController < ApplicationController
  include ServiceErrorFields

  # The start of each service message, and the form field it is about.
  REIMBURSEMENT_ERROR_FIELDS = { "Reimbursement amount" => :amount }.freeze

  before_action :set_expense
  before_action :set_eligible_tenancies, only: %i[new create]

  def new
    if @expense.voided? || @expense.superseded?
      return redirect_to @expense, alert: "Cannot reimburse a voided or corrected expense."
    end

    if @expense.fully_reimbursed?
      return redirect_to @expense, alert: "This expense has already been fully reimbursed."
    end

    if @expense.remaining_reimbursable_cents <= 0
      return redirect_to @expense, alert: "This expense has no reimbursable amount available."
    end

    default_tenancy = @tenancies.find { |t| (@tenancy_remaining_cents[t.id] || 0) > 0 } || @tenancies.first
    @selected_remaining_cents = default_tenancy ? (@tenancy_remaining_cents[default_tenancy.id] || 0) : @expense.remaining_reimbursable_cents

    @charge = Charge.new(
      tenancy: default_tenancy,
      amount_cents: (@selected_remaining_cents.positive? ? @selected_remaining_cents : nil),
      charge_date: @expense.paid_on,
      due_on: @expense.paid_on,
      description: @expense.description
    )
  end

  def create
    tenancy_id = reimbursement_params[:tenancy_id]
    tenancy = @tenancies.find { |t| t.id.to_s == tenancy_id.to_s }

    unless tenancy
      @charge = Charge.new(reimbursement_params)
      @charge.errors.add(:tenancy, "must belong to the expense property or unit")
      @selected_remaining_cents = @expense.remaining_reimbursable_cents
      return render :new, status: :unprocessable_content
    end

    result = Charges::CreateReimbursementService.call(
      expense: @expense,
      tenancy: tenancy,
      amount: reimbursement_params[:amount],
      charge_date: reimbursement_params[:charge_date],
      due_on: reimbursement_params[:due_on],
      description: reimbursement_params[:description]
    )

    if result.success?
      redirect_to @expense, notice: "Reimbursement charge posted."
    else
      @charge = result.failure.data&.fetch(:charge, nil) || Charge.new(reimbursement_params)
      add_service_error(@charge, result.failure.error, REIMBURSEMENT_ERROR_FIELDS) if @charge.errors.empty?
      @selected_remaining_cents = @tenancy_remaining_cents.fetch(tenancy.id, @expense.remaining_reimbursable_cents)
      render :new, status: :unprocessable_content
    end
  end

  private

    def set_expense
      @expense = current_entity.expenses.find(params.expect(:expense_id))
    end

    def set_eligible_tenancies
      # The form labels each option with its tenants, so preload the join rows
      # that `all_tenant_parties` reads rather than the `parties` through-association.
      @tenancies = @expense.eligible_tenancies.to_a
      caps = {} # : Hash[Integer, Integer]
      @tenancies.each do |tenancy|
        caps[tenancy.id] = @expense.remaining_reimbursable_cents_for_tenancy(tenancy)
      end
      @tenancy_remaining_cents = caps
    end

    def reimbursement_params
      params.require(:charge).permit(
        :tenancy_id, :amount, :charge_date, :due_on, :description
      )
    end
end
