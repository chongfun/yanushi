class SettingsController < ApplicationController
  allow_read_only_access

  def show
    @user = authenticated_user
  end

  def update
    @user = authenticated_user

    if @user.update(settings_params)
      redirect_to settings_path, notice: "Settings saved.", status: :see_other
    else
      render :show, status: :unprocessable_content
    end
  end

  private

    def settings_params
      params.expect(user: [ :timezone ])
    end
end
