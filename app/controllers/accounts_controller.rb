class AccountsController < ApplicationController
  before_action :set_account, only: %i[show edit update]

  def index
    @accounts = current_entity.accounts.order(:account_type, :key)
    @escrow_custody = Accounting::EscrowCustodyQuery.call(entity: current_entity)
    raw_sums = Posting.joins(:journal_entry)
                      .where(account_id: @accounts.map(&:id))
                      .where("journal_entries.occurred_on <= ?", Date.current)
                      .group(:account_id)
                      .sum(:amount_cents) # : Hash[Integer, Integer]
    balances = {} # : Hash[Integer, Integer]
    @accounts.each do |acc|
      balances[acc.id] = Accounting::NaturalBalance.convert(acc, raw_sums[acc.id] || 0)
    end
    @balances = balances
  end

  def show
    @date_range = Accounting::DateRange.parse(params)
    @properties = current_entity.properties.order(:address)
    @tenancies = current_entity.tenancies.includes(:property, :rentable_unit).order("properties.address ASC, tenancies.id DESC")

    if params[:property_id].present?
      @selected_property = current_entity.properties.find_by(id: params[:property_id])
      return head :not_found if @selected_property.nil?
    end

    if params[:tenancy_id].present?
      @selected_tenancy = current_entity.tenancies.find_by(id: params[:tenancy_id])
      return head :not_found if @selected_tenancy.nil?
    end

    if @selected_property && @selected_tenancy
      sel_prop = @selected_property
      sel_ten = @selected_tenancy
      if sel_prop && sel_ten && sel_ten.rentable_unit.property_id != sel_prop.id
        return head :not_found
      end
    end

    unless @date_range.valid?
      flash.now[:alert] = @date_range.errors.to_sentence
    end

    @activity_result = Accounting::AccountActivityQuery.call(
      account: @account,
      date_range: @date_range,
      property: @selected_property,
      tenancy: @selected_tenancy
    )
  end

  def new
    @account = current_entity.accounts.new(account_subtype: "operating_cash", active: true)
  end

  def create
    attrs = create_account_params
    subtype = attrs[:account_subtype].to_s
    @account = current_entity.accounts.new(attrs)
    @account.active = true
    @account.account_type = subtype == "credit_card" ? "liability" : "asset"

    if Account::FINANCIAL_SUBTYPES.include?(subtype)
      @account.key = generate_unique_account_key(subtype, @account.name)
    else
      @account.errors.add(:account_subtype, "must be operating checking, escrow cash, or credit card")
      return render :new, status: :unprocessable_content
    end

    if @account.save
      redirect_to accounts_path, notice: "#{@account.name} created.", status: :see_other
    else
      render :new, status: :unprocessable_content
    end
  end

  def edit
    head :not_found unless @account.financial?
  end

  def update
    return head :not_found unless @account.financial?

    if @account.update(update_account_params)
      redirect_to accounts_path, notice: "#{@account.name} updated.", status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  end

  private

    def set_account
      @account = current_entity.accounts.find(params.expect(:id))
    rescue ActiveRecord::RecordNotFound
      head :not_found
    end

    def create_account_params
      params.require(:account).permit(:name, :account_subtype, :institution_name, :last_four)
    end

    def update_account_params
      params.require(:account).permit(:name, :institution_name, :last_four, :active)
    end

    def generate_unique_account_key(subtype, name)
      slug = name.to_s.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
      base = "#{subtype}_#{slug.presence || 'account'}"
      candidate = base
      suffix = 2
      while current_entity.accounts.exists?(key: candidate)
        candidate = "#{base}_#{suffix}"
        suffix += 1
      end
      candidate
    end
end
