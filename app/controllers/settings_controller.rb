class SettingsController < ApplicationController
  def show
    @entity = current_entity
  end

  def update
    @entity = current_entity

    if @entity.update(settings_params)
      redirect_to settings_path, notice: "Settings saved.", status: :see_other
    else
      render :show, status: :unprocessable_content
    end
  end

  private

    def settings_params
      params.expect(entity: [ :timezone ])
    end
end
