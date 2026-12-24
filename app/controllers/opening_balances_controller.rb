class OpeningBalancesController < ApplicationController
  include ServiceErrorFields

  # The start of each service message, and the form field it is about.
  OPENING_BALANCE_ERROR_FIELDS = {
    "Cutover date" => :occurred_on,
    "Account" => :account_id,
    "Cannot target Opening Balance Equity" => :account_id,
    "Amount" => :amount,
    "Tenancy" => :tenancy_id,
    "Property" => :property_id,
    "Party" => :party_id
  }.freeze

  before_action :set_form_data, only: %i[new create]
  before_action :set_opening_balance, only: :void

  def index
    @opening_balances = current_entity.opening_balances
      .includes(:account, :property, :rentable_unit, :tenancy, :party)
      .order(occurred_on: :desc, id: :desc)
  end

  def new
    @opening_balance = current_entity.opening_balances.build(occurred_on: Date.current, direction: "debit")
  end

  def create
    attrs = opening_balance_params
    selected_account = current_entity.accounts.active.where.not(key: "opening_balance_equity").find_by(id: raw_account_id)
    result = Accounting::OpeningBalances::CreateService.call(
      entity: current_entity,
      account: selected_account,
      direction: attrs[:direction],
      occurred_on: attrs[:occurred_on],
      amount: attrs[:amount],
      property_id: attrs[:property_id],
      rentable_unit_id: attrs[:rentable_unit_id],
      tenancy_id: attrs[:tenancy_id],
      party_id: attrs[:party_id],
      memo: attrs[:memo]
    )

    if result.success?
      redirect_to opening_balances_path, notice: "Opening balance posted.", status: :see_other
    else
      @opening_balance = current_entity.opening_balances.build(attrs.except(:amount).merge(account: selected_account))
      add_service_error(@opening_balance, result.failure.error, OPENING_BALANCE_ERROR_FIELDS)
      render :new, status: :unprocessable_content
    end
  end

  def void
    result = Accounting::OpeningBalances::VoidService.call(entity: current_entity, opening_balance: @opening_balance)
    if result.success?
      redirect_to opening_balances_path, notice: "Opening balance voided.", status: :see_other
    else
      redirect_to opening_balances_path, alert: result.failure.error, status: :see_other
    end
  end

  private

    def set_opening_balance
      @opening_balance = current_entity.opening_balances.find(params.expect(:id))
    end

    def set_form_data
      @accounts = current_entity.accounts.active.where.not(key: "opening_balance_equity").order(:account_type, :name)
      @properties = current_entity.properties.order(:address)
      @tenancies = current_entity.tenancies.includes(:rentable_unit, :property).order(commencement_date: :desc)
      @parties = current_entity.parties.order(:display_name)
    end

    def raw_account_id
      params.dig(:opening_balance, :account_id)
    end

    def opening_balance_params
      params.require(:opening_balance).permit(
        :direction,
        :occurred_on,
        :amount,
        :property_id,
        :rentable_unit_id,
        :tenancy_id,
        :party_id,
        :memo
      )
    end
end
