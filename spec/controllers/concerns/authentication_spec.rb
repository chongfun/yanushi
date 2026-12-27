require "rails_helper"

RSpec.describe Authentication, type: :controller do
  controller(ApplicationController) do
    allow_unauthenticated_access only: %i[sign_out_test sign_in_test after_auth_test]

    def sign_out_test
      session[:stale_key] = "present"
      terminate_session
      render plain: session[:stale_key].to_s
    end

    def sign_in_test
      session[:fixation_probe] = "stale"
      start_new_session_for(User.find(params[:user_id]))
      render plain: session[:fixation_probe].to_s
    end

    def after_auth_test
      session[:return_to_after_authenticating] = params[:return_to]
      render plain: after_authentication_url
    end
  end

  it "terminates session safely and resets session when Current.session is nil" do
    routes.draw { post "sign_out_test" => "anonymous#sign_out_test" }

    post :sign_out_test
    expect(response.body).to eq("")
    expect(cookies[:session_id]).to be_blank
  end

  it "resets Rails session state on sign-in" do
    user = create(:user)
    routes.draw { post "sign_in_test" => "anonymous#sign_in_test" }

    post :sign_in_test, params: { user_id: user.id }
    expect(response.body).to eq("")
  end

  it "rejects external and protocol-relative return_to values" do
    routes.draw { get "after_auth_test" => "anonymous#after_auth_test" }

    [ "https://evil.example/phish", "//evil.example/phish" ].each do |unsafe_url|
      get :after_auth_test, params: { return_to: unsafe_url }
      expect(response.body).to eq(root_url)
    end

    get :after_auth_test, params: { return_to: "/e/1/properties?page=2" }
    expect(response.body).to eq("/e/1/properties?page=2")
  end
end
