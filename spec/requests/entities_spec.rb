require "rails_helper"

RSpec.describe "Entities and Memberships", type: :request do
  let(:user) { create(:user) }
  let(:personal_entity) { user.default_entity }

  before do
    sign_in_as(user)
  end

  describe "GET /entities" do
    it "lists the user's entity memberships and marks the current entity" do
      llc = create(:entity, name: "Oak Holdings LLC", entity_type: "llc", timezone: "America/Los_Angeles")
      create(:membership, user: user, entity: llc, role: "manager")

      get entities_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Personal")
      expect(response.body).to include("Current")
      expect(response.body).to include("Oak Holdings LLC")
      expect(response.body).to include("Manager")
    end
  end

  describe "GET /entities/new and POST /entities" do
    it "renders the new entity form" do
      get new_entity_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("New Entity")
    end

    it "creates a new entity with an owner membership and switches the current session" do
      expect {
        post entities_path, params: { entity: { name: "Oak Street LLC", entity_type: "llc", timezone: "America/New_York" } }
      }.to change(Entity, :count).by(1).and change(Membership, :count).by(1)

      new_entity = Entity.find_by!(name: "Oak Street LLC")
      expect(user.memberships.find_by!(entity: new_entity).role).to eq("owner")
      expect(user.sessions.last.current_entity).to eq(new_entity)
      expect(response).to redirect_to(root_path)
      expect(response).to have_http_status(:see_other)
    end

    it "renders unprocessable_content when params are invalid" do
      expect {
        post entities_path, params: { entity: { name: "   ", entity_type: "llc", timezone: "UTC" } }
      }.not_to change(Entity, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("prohibited this entity from being saved")
    end
  end

  describe "POST /entities/:id/switch and cross-entity isolation" do
    it "switches the active entity and isolates portfolio data between entities" do
      personal_prop = create(:property, entity: personal_entity, address: "100 Personal Way")
      llc = create(:entity, name: "Blue Ridge LLC", entity_type: "llc")
      create(:membership, user: user, entity: llc, role: "owner")
      llc_prop = create(:property, entity: llc, address: "200 LLC Blvd")

      get portfolio_path
      expect(response.body).to include(personal_prop.address)
      expect(response.body).not_to include(llc_prop.address)

      post switch_entity_path(llc)
      expect(response).to redirect_to(root_path)
      expect(user.sessions.last.current_entity).to eq(llc)

      get portfolio_path
      expect(response.body).to include(llc_prop.address)
      expect(response.body).not_to include(personal_prop.address)
    end

    it "returns not_found when attempting to switch to an entity without membership" do
      stranger_entity = create(:entity, name: "Stranger LLC")

      post switch_entity_path(stranger_entity)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /entities/:id/edit and PATCH /entities/:id" do
    it "allows owners to edit and update an entity" do
      get edit_entity_path(personal_entity)
      expect(response).to have_http_status(:ok)

      patch entity_path(personal_entity), params: {
        entity: { name: "Renamed Personal", entity_type: "trust", timezone: "America/Chicago" }
      }

      expect(response).to redirect_to(entities_path)
      expect(personal_entity.reload.name).to eq("Renamed Personal")
      expect(personal_entity.entity_type).to eq("trust")
      expect(personal_entity.timezone).to eq("America/Chicago")
    end

    it "renders unprocessable_content on invalid update" do
      patch entity_path(personal_entity), params: {
        entity: { name: "", entity_type: "individual", timezone: "UTC" }
      }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "forbids managers and accountant_read_only members from editing or updating entity settings" do
      managed = create(:entity, name: "Managed Co")
      create(:membership, user: user, entity: managed, role: "manager")

      get edit_entity_path(managed)
      expect(response).to have_http_status(:forbidden)

      patch entity_path(managed), params: { entity: { name: "Hijacked", entity_type: "llc", timezone: "UTC" } }
      expect(response).to have_http_status(:forbidden)
      expect(managed.reload.name).to eq("Managed Co")

      audit_co = create(:entity, name: "Audit Co")
      create(:membership, user: user, entity: audit_co, role: "accountant_read_only")

      get edit_entity_path(audit_co)
      expect(response).to have_http_status(:forbidden)

      patch entity_path(audit_co), params: { entity: { name: "Tampered", entity_type: "llc", timezone: "UTC" } }
      expect(response).to have_http_status(:forbidden)
    end

    it "allows an owner to update an owned entity even while viewing a read-only entity" do
      audit_co = create(:entity, name: "Audit Co")
      create(:membership, user: user, entity: audit_co, role: "accountant_read_only")
      post switch_entity_path(audit_co)

      patch entity_path(personal_entity), params: {
        entity: { name: "Updated While Read Only", entity_type: "individual", timezone: "UTC" }
      }

      expect(response).to redirect_to(entities_path)
      expect(personal_entity.reload.name).to eq("Updated While Read Only")
    end
  end

  describe "accountant_read_only access enforcement" do
    let(:client_entity) { create(:entity, name: "Client Portfolio LLC", entity_type: "llc") }
    let!(:client_property) { create(:property, entity: client_entity, address: "55 Audit Ave") }

    before do
      create(:membership, user: user, entity: client_entity, role: "accountant_read_only")
      post switch_entity_path(client_entity)
    end

    it "allows GET navigation across reporting and portfolio routes and renders Read-only badge" do
      [ root_path, portfolio_path, money_path, inbox_path, reports_path, accounts_path ].each do |path|
        get path
        expect(response).to have_http_status(:ok), "expected GET #{path} to return 200"
      end

      expect(response.body).to include("Read-only")
    end

    it "blocks HTML, JSON, and Turbo Stream mutations with 403 Forbidden" do
      expect {
        post properties_path, params: { property: { address: "99 Blocked St", asset_type: "single_family" } }
      }.not_to change(Property, :count)
      expect(response).to have_http_status(:forbidden)

      expect {
        post parties_path, params: { party: { display_name: "Blocked Tenant", party_type: "individual" } }
      }.not_to change(Party, :count)
      expect(response).to have_http_status(:forbidden)

      expect {
        delete property_path(client_property), headers: { "Accept" => "application/json" }
      }.not_to change(Property, :count)
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)).to eq({ "error" => "You have read-only access to this entity." })

      expect {
        post properties_path,
             params: { property: { address: "Turbo Blocked" } },
             headers: { "Accept" => "text/vnd.turbo-stream.html" }
      }.not_to change(Property, :count)
      expect(response).to have_http_status(:forbidden)
    end

    it "still allows personal settings, entity creation/switching, and signing out" do
      patch settings_path, params: { user: { timezone: "America/Los_Angeles" } }
      expect(response).to redirect_to(settings_path)

      post switch_entity_path(personal_entity)
      expect(response).to redirect_to(root_path)
      expect(user.sessions.last.current_entity).to eq(personal_entity)

      post switch_entity_path(client_entity)
      delete session_path
      expect(response).to redirect_to(new_session_path)
    end
  end

  describe "revoked membership fallback" do
    it "falls back to another valid membership if current_entity membership is removed" do
      second_entity = create(:entity, name: "Fallback LLC", entity_type: "llc")
      second_membership = create(:membership, user: user, entity: second_entity, role: "owner")
      post switch_entity_path(second_entity)
      expect(user.sessions.last.current_entity_id).to eq(second_entity.id)

      second_membership.destroy!

      get root_path
      expect(response).to have_http_status(:ok)
      expect(user.sessions.last.reload.current_entity_id).to eq(personal_entity.id)
    end
  end
end
