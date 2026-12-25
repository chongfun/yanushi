class ExpensesController < ApplicationController
  include IndexFilters
  include Pagination

  before_action :set_expense, only: %i[show correction correct void]
  before_action :require_active_expense, only: %i[correction correct]
  before_action :set_nested_property, only: %i[new create]
  before_action :set_form_data, only: %i[new create correction correct]

  def index
    @properties = current_entity.properties.order(:address)
    @active_years = Accounting::ActiveYearsQuery.call(entity: current_entity)
    property_id = filter_property_id(@properties)
    year_range = filter_year_range
    expense_kind = filter_expense_kind
    search = params[:search].to_s.strip.presence
    @filters = { property_id: property_id, year: year_range&.year, expense_kind: expense_kind, search: search }.compact # : filters

    result = Expenses::ListQuery.call(
      entity: current_entity,
      property_id: property_id,
      expense_kind: expense_kind,
      date_range: year_range,
      search: search
    )
    @paid_total_cents = result.paid_total_cents
    @voided_total_cents = result.voided_total_cents
    @expenses = paginate(result.expenses)
      .includes(:property, :rentable_unit, :superseded_by, :superseded_expense, :reimbursement_charges, expense_lines: [ :property, :rentable_unit ])
  end

  def show
    @expense_lines = @expense.expense_lines.includes(:property, :rentable_unit).to_a
    @reimbursements = @expense.reimbursement_charges.includes(tenancy: :rentable_unit).order(:created_at)
    @document_attachments = @expense.document_attachments.includes(file_attachment: :blob).recent_first.to_a
  end

  def new
    @expense_form = Expenses::CreateForm.new(
      entity: current_entity,
      property: @nested_property,
      params: { paid_on: Date.current }
    )
  end

  def create
    @expense_form = Expenses::CreateForm.new(entity: current_entity, property: @nested_property, params: expense_params)

    if (expense = @expense_form.save)
      @expense = expense
      render_recorded_expense
    else
      render_create_failure
    end
  end

  def correction
    @correction_form = Expenses::CorrectForm.new(expense: @expense)
  end

  def correct
    @correction_form = Expenses::CorrectForm.new(expense: @expense, params: expense_params)

    if (replacement = @correction_form.save)
      redirect_to replacement, notice: "Expense corrected.", status: :see_other
    else
      render :correction, status: :unprocessable_content
    end
  end

  def void
    result = Expenses::VoidService.call(expense: @expense, entity: current_entity)
    if result.success?
      redirect_to @expense, notice: "Expense voided and reversed.", status: :see_other
    else
      redirect_to @expense, alert: result.failure.error, status: :see_other
    end
  end

  private

    def filter_expense_kind
      kind = params[:expense_kind].to_s.strip
      Expenses::AccountMap::LINE_KINDS.include?(kind) ? kind : nil
    end

    def set_expense
      @expense = current_entity.expenses.find(params.expect(:id))
    end

    def require_active_expense
      return unless @expense.voided? || @expense.superseded?

      redirect_to @expense, alert: "This expense has already been corrected or voided."
    end

    def set_nested_property
      prop_id = params[:property_id] || params[:rental_property_id]
      @nested_property = current_entity.properties.find(prop_id) if prop_id.present?
    end

    def set_form_data
      entity = current_entity
      @properties = entity.properties.includes(:rentable_units).order(:address)
      @payment_accounts = entity.accounts.payment_sources_for_expenses
    end

    def expense_params
      params.require(:expense).permit(
        :property_id, :rentable_unit_id, :payment_account_id, :expense_kind, :amount,
        :paid_on, :vendor_name, :external_reference, :description, :split_mode,
        expense_lines_attributes: %i[property_id rentable_unit_id line_kind amount memo _destroy]
      )
    end

    def render_recorded_expense
      respond_to do |format|
        if (nested = @nested_property)
          format.html { redirect_to property_activity_path(nested), notice: "Expense recorded." }
          format.turbo_stream do
            ytd_range = Accounting::DateRange.new(
              from: Date.current.beginning_of_year,
              through: Date.current
            )
            @ytd_summary = Accounting::PropertySummaryQuery.call(property: nested, date_range: ytd_range)
            recent_range = Accounting::DateRange.new(through: Date.current)
            @recent_activity = Accounting::PropertyLedgerQuery.call(property: nested, date_range: recent_range, limit: 5)
            @security_deposits_held_cents = Accounting::SecurityDepositBalanceQuery.call(property: nested)
            render "expenses/create", formats: [ :turbo_stream ]
          end
        else
          format.html { redirect_to @expense, notice: "Expense recorded." }
          format.turbo_stream { redirect_to @expense, notice: "Expense recorded.", status: :see_other }
        end
        format.json { render :show, status: :created, location: @expense }
      end
    end

    def render_create_failure
      respond_to do |format|
        format.html { render :new, status: :unprocessable_content }
        format.turbo_stream do
          if @nested_property
            render turbo_stream: turbo_stream.update(
              "modal-frame",
              partial: "expenses/form",
              locals: {
                expense_form: @expense_form,
                form_context: :dialog,
                nested_property: @nested_property,
                properties: @properties,
                payment_accounts: @payment_accounts
              }
            ), status: :unprocessable_content
          else
            render :new, formats: [ :html ], content_type: "text/html", status: :unprocessable_content
          end
        end
        format.json { render json: @expense_form.errors, status: :unprocessable_content }
      end
    end
end
