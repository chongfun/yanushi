class EntitiesController < ApplicationController
  allow_read_only_access

  before_action :set_membership_and_entity, only: %i[edit update]
  before_action :require_entity_manager, only: %i[edit update]

  def index
    @memberships = authenticated_user.memberships.includes(:entity).order(:created_at, :id)
  end

  def new
    @entity = Entity.new(timezone: authenticated_user.timezone)
  end

  def create
    @entity = Entity.new(entity_params)
    created = false

    Entity.transaction do
      if @entity.save
        authenticated_user.memberships.create!(entity: @entity, role: "owner")
        created = true
      else
        raise ActiveRecord::Rollback
      end
    end

    if created
      Current.session&.update!(current_entity: @entity)
      redirect_to root_path, notice: "Switched to #{@entity.name}.", status: :see_other
    else
      render :new, status: :unprocessable_content
    end
  end

  def edit
  end

  def update
    if @entity.update(entity_params)
      redirect_to entities_path, notice: "#{@entity.name} updated.", status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  end

  def switch
    membership = authenticated_user.memberships.includes(:entity).find_by!(entity_id: params.expect(:id))
    Current.session&.update!(current_entity: membership.entity)
    redirect_to root_path, notice: "Switched to #{membership.entity.name}.", status: :see_other
  end

  private

    def set_membership_and_entity
      @membership = authenticated_user.memberships.includes(:entity).find_by!(entity_id: params.expect(:id))
      @entity = @membership.entity
    end

    def require_entity_manager
      return if @membership.can_manage_entity?

      respond_to do |format|
        format.html { render plain: "Only entity owners can manage entity settings.", status: :forbidden }
        format.turbo_stream { head :forbidden }
        format.json { render json: { error: "Only entity owners can manage entity settings." }, status: :forbidden }
        format.any { head :forbidden }
      end
    end

    def entity_params
      params.expect(entity: [ :name, :entity_type, :timezone ])
    end
end
