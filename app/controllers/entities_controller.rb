class EntitiesController < ApplicationController
  before_action :set_membership_and_entity, only: %i[edit update]

  def home
    redirect_to dashboard_path(entity_id: current_entity.id)
  end

  def index
    @memberships = authenticated_user.memberships.includes(:entity).order(:created_at, :id)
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

  def switch
    membership = authenticated_user.memberships.includes(:entity).find_by!(entity_id: params.expect(:id))
    Current.session&.update!(current_entity: membership.entity)
    redirect_to dashboard_path(entity_id: membership.entity.id), notice: "Switched to #{membership.entity.name}.", status: :see_other
  end

  private

    def set_membership_and_entity
      @membership = authenticated_user.memberships.includes(:entity).find_by!(entity_id: params.expect(:id))
      @entity = @membership.entity
    end

    def entity_params
      params.expect(entity: [ :name, :entity_type, :timezone ])
    end
end
