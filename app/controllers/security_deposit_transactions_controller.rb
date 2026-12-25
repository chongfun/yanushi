class SecurityDepositTransactionsController < ApplicationController
  before_action :set_transaction

  def show
    @journal_entries = @transaction.journal_entries.includes(postings: :account).order(:occurred_on, :id)
  end

  def correction
    if @transaction.voided? || @transaction.superseded?
      redirect_to security_deposit_transaction_path(@transaction), alert: "This transaction cannot be corrected."
      return
    end

    @replacement_transaction = @transaction.dup
    @parties = current_entity.parties.order(:display_name)
    @cash_accounts = Account.for_correction_select(current_entity.accounts.payment_sources_for_cash, @transaction.payment_account)
    @active_charges = load_active_charges
  end

  def correct
    result = SecurityDepositTransactions::CorrectService.call(
      transaction: @transaction,
      amount: transaction_params[:amount],
      occurred_on: transaction_params[:occurred_on],
      party_id: transaction_params[:party_id],
      charge_id: transaction_params[:charge_id],
      payment_account_id: transaction_params.key?(:payment_account_id) ? transaction_params[:payment_account_id] : :not_set,
      external_reference: transaction_params[:external_reference],
      memo: transaction_params[:memo]
    )

    if result.success?
      replacement = result.value!.data[:replacement]
      redirect_to security_deposit_transaction_path(replacement), notice: "Deposit transaction corrected."
    else
      failure = result.failure
      @parties = current_entity.parties.order(:display_name)
      @cash_accounts = Account.for_correction_select(current_entity.accounts.payment_sources_for_cash, @transaction.payment_account)
      @active_charges = load_active_charges
      @replacement_transaction = @transaction.dup
      @replacement_transaction.assign_attributes(transaction_params)
      @replacement_transaction.errors.add(failure.field || :base, failure.error)
      render :correction, status: :unprocessable_entity
    end
  end

  def void
    result = SecurityDepositTransactions::VoidService.call(
      transaction: @transaction,
      reason: params[:reason]
    )

    if result.success?
      redirect_to tenancy_security_deposit_path(@transaction.tenancy), notice: "Deposit transaction voided."
    else
      redirect_to security_deposit_transaction_path(@transaction), alert: result.failure.error
    end
  end

  private

    def load_active_charges
      @transaction.security_deposit.tenancy.charges.posted.active.order(charge_date: :desc)
    end

    def set_transaction
      @transaction = SecurityDepositTransaction.joins(security_deposit: { tenancy: { rentable_unit: :property } })
                                              .where(properties: { entity_id: current_entity.id })
                                              .preload(security_deposit: { tenancy: [ { tenancy_parties: :party }, { rentable_unit: :property } ] })
                                              .find(params[:id])
    end

    def transaction_params
      params.require(:security_deposit_transaction).permit(
        :amount, :occurred_on, :party_id, :charge_id, :payment_account_id, :external_reference, :memo
      )
    end
end
