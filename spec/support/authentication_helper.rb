module AuthenticationHelper
  def sign_in_as(user, entity: nil)
    @signed_out = false
    target_entity = entity || user.default_entity
    @signed_in_entity_id = target_entity&.id

    session = user.sessions.create!(
      current_entity: target_entity,
      user_agent: "TestAgent",
      ip_address: "127.0.0.1"
    )
    if respond_to?(:cookies)
      ActionDispatch::TestRequest.create.cookie_jar.tap do |cookie_jar|
        cookie_jar.signed[:session_id] = session.id
        cookies["session_id"] = cookie_jar[:session_id]
      end
    elsif respond_to?(:visit)
      visit new_session_path
      fill_in "email", with: user.email
      fill_in "password", with: "password"
      click_on "Sign in"
      if entity
        user.sessions.order(:id).last&.update!(current_entity: entity)
        visit dashboard_path(entity_id: entity.id)
      end
    end
    session
  end

  def sign_out
    @signed_out = true
    @signed_in_entity_id = nil

    if respond_to?(:cookies)
      cookies.delete("session_id")
    elsif respond_to?(:visit)
      page.driver.browser.manage.delete_cookie("session_id") rescue nil
    end
    Current.session&.destroy!
  end
end

RSpec.configure do |config|
  config.include AuthenticationHelper, type: :request
  config.include AuthenticationHelper, type: :system

  %i[request system].each do |spec_type|
    config.before(:each, type: spec_type) do
      example_context = self
      integration_session.define_singleton_method(:url_options) do
        remove_instance_variable(:@url_options) if instance_variable_defined?(:@url_options)
        opts = super()
        entity_id = example_context.instance_variable_get(:@signed_in_entity_id)
        if entity_id.nil? && !example_context.instance_variable_get(:@signed_out) && example_context.respond_to?(:user, true)
          entity_id = example_context.send(:user)&.default_entity&.id
        end
        entity_id ? opts.merge(entity_id: entity_id) : opts
      end
    end
  end
end
