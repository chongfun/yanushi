class EntitiesController < ApplicationController
  before_action :require_landlord_access, only: %i[index new create edit update]
  before_action :set_membership_and_entity, only: %i[edit update]

  def home
    if Current.entity
      redirect_to dashboard_path(entity_id: current_entity.id)
    elsif authenticated_user.tenant_portal_access?
      redirect_to tenant_root_path
    else
      render :no_access
    end
  end

  def index
    @memberships = authenticated_user.memberships.includes(:entity).ordered_default
  end

  def new
    @entity = Entity.new(timezone: Current.entity&.timezone || "UTC")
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
      redirect_to dashboard_path(entity_id: @entity.id), notice: "Switched to #{@entity.name}.", status: :see_other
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

  private

    def require_landlord_access
      return if authenticated_user.landlord?

      target = authenticated_user.tenant_portal_access? ? tenant_root_path : root_path
      redirect_to target, alert: "Landlord access is required.", status: :see_other
    end

    def set_membership_and_entity
      @membership = authenticated_user.memberships.includes(:entity).find_by!(entity_id: params.expect(:id))
      @entity = @membership.entity
    end

    def entity_params
      params.expect(entity: [ :name, :entity_type, :timezone ])
    end
end
