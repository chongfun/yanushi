class SettingsController < ApplicationController
  def show
    @entity = current_entity
    load_period_events
  end

  def update
    @entity = current_entity

    if @entity.update(settings_params)
      redirect_to settings_path, notice: "Settings saved.", status: :see_other
    else
      load_period_events
      render :show, status: :unprocessable_content
    end
  end

  private

    def load_period_events
      @period_events = @entity.accounting_period_events.includes(:performed_by).order(created_at: :desc, id: :desc).limit(10)
    end

    def settings_params
      params.expect(entity: [ :timezone, :tenant_facing_name, :mailing_address, :phone_number, :email_address ])
    end
end
