class TransfersController < ApplicationController
  include ServiceErrorFields

  # The start of each service message, and the form field it is about.
  TRANSFER_ERROR_FIELDS = {
    "Transfer date" => :occurred_on,
    "Amount" => :amount,
    "Source account" => :from_account_id,
    "Destination account" => :to_account_id
  }.freeze

  before_action :set_transfer, only: %i[show correction correct void]

  def index
    @transfers = current_entity.transfers
                               .includes(:from_account, :to_account, :superseded_by)
                               .order(occurred_on: :desc, id: :desc)
  end

  def show
    @journal_entries = @transfer.journal_entries.includes(postings: :account).order(:occurred_on, :id)
  end

  def new
    @transfer = current_entity.transfers.new(occurred_on: Date.current)
    load_financial_accounts
  end

  def create
    result = Transfers::CreateService.call(
      entity: current_entity,
      from_account_id: transfer_params[:from_account_id],
      to_account_id: transfer_params[:to_account_id],
      amount: transfer_params[:amount],
      occurred_on: transfer_params[:occurred_on],
      memo: transfer_params[:memo],
      external_reference: transfer_params[:external_reference]
    )

    if result.success?
      created = result.value!.data[:transfer]
      redirect_to transfer_path(created), notice: "Transfer recorded.", status: :see_other
    else
      @transfer = current_entity.transfers.new(transfer_params)
      add_service_error(@transfer, result.failure.error, TRANSFER_ERROR_FIELDS) if @transfer.errors.empty?
      load_financial_accounts
      render :new, status: :unprocessable_content
    end
  end

  def correction
    if @transfer.voided? || @transfer.superseded?
      return redirect_to transfer_path(@transfer), alert: "This transfer cannot be corrected."
    end

    @replacement_transfer = Transfer.new(
      from_account_id: @transfer.from_account_id,
      to_account_id: @transfer.to_account_id,
      amount_cents: @transfer.amount_cents,
      occurred_on: @transfer.occurred_on,
      memo: @transfer.memo,
      external_reference: @transfer.external_reference
    )
    load_financial_accounts(@transfer.from_account, @transfer.to_account)
  end

  def correct
    if @transfer.voided? || @transfer.superseded?
      return redirect_to transfer_path(@transfer), alert: "This transfer cannot be corrected."
    end

    result = Transfers::CorrectService.call(
      transfer: @transfer,
      from_account_id: transfer_params[:from_account_id],
      to_account_id: transfer_params[:to_account_id],
      amount: transfer_params[:amount],
      occurred_on: transfer_params[:occurred_on],
      memo: transfer_params.key?(:memo) ? transfer_params[:memo] : :not_set,
      external_reference: transfer_params.key?(:external_reference) ? transfer_params[:external_reference] : :not_set
    )

    if result.success?
      replacement = result.value!.data[:replacement]
      redirect_to transfer_path(replacement), notice: "Transfer corrected.", status: :see_other
    else
      @replacement_transfer = current_entity.transfers.new(transfer_params)
      add_service_error(@replacement_transfer, result.failure.error, TRANSFER_ERROR_FIELDS)
      load_financial_accounts(@transfer.from_account, @transfer.to_account)
      render :correction, status: :unprocessable_content
    end
  end

  def void
    result = Transfers::VoidService.call(transfer: @transfer, reason: params[:reason])

    if result.success?
      redirect_to transfers_path, notice: "Transfer ##{@transfer.id} voided and reversed.", status: :see_other
    else
      redirect_to transfer_path(@transfer), alert: result.failure.error, status: :see_other
    end
  end

  private

    def set_transfer
      @transfer = current_entity.transfers.find(params.expect(:id))
    end

    def load_financial_accounts(*included_accounts)
      @financial_accounts = Account.for_correction_select(
        current_entity.accounts.payment_sources_for_transfers,
        *included_accounts
      )
    end

    def transfer_params
      params.require(:transfer).permit(:from_account_id, :to_account_id, :amount, :occurred_on, :memo, :external_reference)
    end
end
