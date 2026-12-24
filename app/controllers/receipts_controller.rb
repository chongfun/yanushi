class ReceiptsController < ApplicationController
  include IndexFilters
  include Pagination

  before_action :set_tenancy, only: %i[new create]
  before_action :set_receipt, only: %i[show correction correct void]

  def index
    @properties = current_entity.properties.order(:address)
    @active_years = Accounting::ActiveYearsQuery.call(entity: current_entity)
    @filter_range = filter_year_range
    @filters = {
      property_id: filter_property_id(@properties),
      year: @filter_range&.year,
      search: params[:search].to_s.strip.presence
    }.compact # : filters

    scope = filtered_receipts

    # Aggregates, so the totals do not depend on the page that is displayed.
    @received_total_cents = scope.active.sum(:amount_cents).to_i
    @voided_total_cents = scope.voided.sum(:amount_cents).to_i

    @receipts = paginate(scope)
      .includes(:payer_party, :superseded_by, :superseded_receipt, :imported_transaction, tenancy: [ :property, :rentable_unit ])
      .order(received_on: :desc, created_at: :desc)
  end

  def show
    respond_to do |format|
      format.html
      format.pdf do
        pdf_data = Receipts::ReceiptPdfService.call(receipt: @receipt, view_context: view_context)
        send_data pdf_data,
                  filename: "receipt-#{@receipt.id}.pdf",
                  type: "application/pdf",
                  disposition: "inline"
      end
    end
  end

  def new
    load_form_collections
    @receipt_form = Receipts::CreateForm.prefilled(entity: current_entity, tenancy: @tenancy, balance_cents: @balance_cents)
  end

  def create
    @receipt_form = Receipts::CreateForm.new(entity: current_entity, tenancy: @tenancy, params: receipt_params)

    if (receipt = @receipt_form.save)
      render_recorded_receipt(receipt)
    else
      render_receipt_failure
    end
  end

  def correction
    @correction_form = Receipts::CorrectForm.new(receipt: @receipt)
    load_form_collections
  end

  def correct
    @correction_form = Receipts::CorrectForm.new(receipt: @receipt, params: receipt_params)

    if (replacement = @correction_form.save)
      redirect_to receipt_path(replacement), notice: "Payment corrected. Original payment ##{@receipt.id} has been reversed.", status: :see_other
    else
      load_form_collections
      render :correction, status: :unprocessable_content
    end
  end

  def void
    result = Receipts::VoidService.call(
      receipt: @receipt,
      reason: params[:reason]
    )

    if result.success?
      redirect_to receipt_path(@receipt), notice: "Payment has been voided and accounting entries reversed.", status: :see_other
    else
      redirect_to receipt_path(@receipt), alert: result.failure.error, status: :see_other
    end
  end

  private

    # Index filters live entirely in URL params so a filtered list is
    # shareable and survives a refresh.
    def filtered_receipts
      scope = current_entity.receipts

      if (property_id = @filters[:property_id])
        scope = scope.joins(tenancy: :rentable_unit).where(rentable_units: { property_id: property_id })
      end

      if (range = @filter_range)
        scope = scope.where(received_on: range.from..range.through)
      end

      if (search = @filters[:search])
        pattern = "%#{ActiveRecord::Base.sanitize_sql_like(search)}%"
        scope = scope.joins(:payer_party).where(
          "parties.display_name ILIKE :q OR receipts.external_reference ILIKE :q",
          q: pattern
        )
      end

      scope
    end

    def set_tenancy
      if params[:tenancy_id]
        @tenancy = current_entity.tenancies
                                    .includes({ tenancy_parties: :party }, { rentable_unit: :property })
                                    .find(params[:tenancy_id])
      end
    end

    def set_receipt
      @receipt = current_entity.receipts.find(params.expect(:id))
    end

    def receipt_params
      receipt_p = params[:receipt]
      if receipt_p.is_a?(ActionController::Parameters)
        receipt_p.permit(
          :tenancy_id,
          :payer_party_id,
          :payment_account_id,
          :amount,
          :received_on,
          :payment_method,
          :external_reference,
          :memo
        )
      else
        ActionController::Parameters.new.permit(
          :tenancy_id,
          :payer_party_id,
          :payment_account_id,
          :amount,
          :received_on,
          :payment_method,
          :external_reference,
          :memo
        )
      end
    end

    def load_form_collections
      @parties = current_entity.parties.order(:display_name)
      if (t = @tenancy)
        @balance_cents = Accounting::TenancyBalanceQuery.balance_cents_as_of(tenancy: t, as_of: Date.current)
      else
        @tenancies = current_entity.tenancies.includes({ tenancy_parties: :party }, :property, :rentable_unit).order(:id)
      end
    end

    def render_recorded_receipt(receipt)
      respond_to do |format|
        format.html do
          redirect_path = @tenancy ? tenancy_path(@tenancy) : receipt_path(receipt)
          redirect_to redirect_path, notice: "Payment recorded.", status: :see_other
        end
        format.turbo_stream do
          if (t = @tenancy)
            @balance_cents = Accounting::TenancyBalanceQuery.balance_cents_as_of(tenancy: t, as_of: Date.current)
            @recent_activity_rows = Accounting::RecentTenantReceivableActivityQuery.call(tenancy: t)
            render "receipts/create", formats: [ :turbo_stream ]
          else
            redirect_to receipt_path(receipt), notice: "Payment recorded.", status: :see_other
          end
        end
      end
    end

    # Validation failures render the same form the request came from: the
    # dialog re-renders inside the modal frame with a 422; standalone pages
    # (which submit to an explicit .html action URL) re-render the full page.
    def render_receipt_failure
      load_form_collections
      respond_to do |format|
        format.html { render :new, status: :unprocessable_content }
        format.turbo_stream do
          if (t = @tenancy)
            render turbo_stream: turbo_stream.update("modal-frame",
                     partial: "receipts/form",
                     locals: { receipt_form: @receipt_form, fixed_tenancy: t, form_context: :dialog, parties: @parties, balance_cents: @balance_cents }),
                   status: :unprocessable_content
          else
            render :new, formats: [ :html ], content_type: "text/html", status: :unprocessable_content
          end
        end
      end
    end
end
