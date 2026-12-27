class PartiesController < ApplicationController
  include Pagination

  before_action :set_party, only: %i[show edit update destroy]

  def index
    raw_type = params[:party_type].to_s
    party_type = Party::PARTY_TYPES.include?(raw_type) ? raw_type : nil
    search = params[:search].to_s.strip.presence
    @filters = { party_type: party_type, search: search }.compact # : filters

    scope = current_entity.parties.includes(:party_aliases, :tenancy_parties).order(:display_name)
    scope = scope.where(party_type: party_type) if party_type
    if search
      pattern = "%#{ActiveRecord::Base.sanitize_sql_like(search)}%"
      scope = scope.where(
        "parties.display_name ILIKE :q OR parties.email_address ILIKE :q OR parties.phone_number ILIKE :q " \
        "OR EXISTS (SELECT 1 FROM party_aliases WHERE party_aliases.party_id = parties.id AND party_aliases.alias_name ILIKE :q)",
        q: pattern
      )
    end
    @parties = paginate(scope).to_a
  end

  def show
    @tenancy_participations = @party.tenancy_parties
                                    .includes(tenancy: [ :property, :rentable_unit ])
                                    .order(effective_from: :desc, id: :desc)
    @portal_access = @party.current_tenant_portal_access
    @can_invite_to_portal = @party.tenant_on_any_tenancy?
  end

  def new
    @party = Party.new(party_type: "individual")
  end

  def edit
  end

  def create
    @party = current_entity.parties.new(party_params)

    respond_to do |format|
      if @party.save
        format.html { redirect_to @party, notice: "Party created." }
        format.json { render :show, status: :created, location: @party }
      else
        format.html { render :new, status: :unprocessable_content }
        format.json { render json: @party.errors, status: :unprocessable_content }
      end
    end
  end

  def update
    respond_to do |format|
      if @party.update(party_params)
        format.html { redirect_to @party, notice: "Party updated.", status: :see_other }
        format.json { render :show, status: :ok, location: @party }
      else
        format.html { render :edit, status: :unprocessable_content }
        format.json { render json: @party.errors, status: :unprocessable_content }
      end
    end
  end

  def destroy
    if @party.destroy
      respond_to do |format|
        format.html { redirect_to parties_path, notice: "Party deleted.", status: :see_other }
        format.json { head :no_content }
      end
    else
      respond_to do |format|
        format.html { redirect_to @party, alert: @party.errors.full_messages.to_sentence, status: :see_other }
        format.json { render json: @party.errors, status: :unprocessable_content }
      end
    end
  end

  private

    def set_party
      @party = current_entity.parties.find(params.expect(:id))
    end

    def party_params
      params.require(:party).permit(
        :display_name,
        :party_type,
        :email_address,
        :phone_number,
        :mailing_address,
        party_aliases_attributes: %i[id alias_name _destroy]
      )
    end
end
