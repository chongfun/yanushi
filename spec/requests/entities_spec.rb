require "rails_helper"

RSpec.describe "Entities and URL Scoping", type: :request do
  let(:user) { create(:user) }
  let(:personal_entity) { user.default_entity }

  before do
    sign_in_as(user)
  end

  describe "GET /" do
    it "redirects to the session's current entity dashboard" do
      get root_path
      expect(response).to redirect_to(dashboard_path(entity_id: personal_entity.id))
    end

    it "falls back to another valid membership when current_entity membership is removed" do
      co_owner = create(:user)
      second_entity = create(:entity, name: "Fallback LLC", entity_type: "llc")
      second_membership = create(:membership, user: user, entity: second_entity, role: "owner")
      create(:membership, user: co_owner, entity: second_entity, role: "owner")

      get dashboard_path(entity_id: second_entity.id)
      expect(user.sessions.last.reload.current_entity_id).to eq(second_entity.id)

      second_membership.destroy!

      get root_path
      expect(response).to redirect_to(dashboard_path(entity_id: personal_entity.id))
      expect(user.sessions.last.reload.current_entity_id).to eq(personal_entity.id)
    end
  end

  describe "GET /entities" do
    it "lists the user's entities and marks the current entity" do
      llc = create(:entity, name: "Oak Holdings LLC", entity_type: "llc", timezone: "America/Los_Angeles")
      create(:membership, user: user, entity: llc, role: "owner")

      get entities_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Personal")
      expect(response.body).to include("Current")
      expect(response.body).to include("Oak Holdings LLC")
      expect(response.body).to include("Owner")
      expect(response.body).to include('data-turbo-prefetch="false"')
    end
  end

  describe "GET /entities/new and POST /entities" do
    it "renders the new entity form" do
      get new_entity_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("New entity")
    end

    it "creates a new entity with an owner membership, updates session default, and redirects to its dashboard" do
      expect {
        post entities_path, params: { entity: { name: "Oak Street LLC", entity_type: "llc", timezone: "America/New_York" } }
      }.to change(Entity, :count).by(1).and change(Membership, :count).by(1)

      new_entity = Entity.find_by!(name: "Oak Street LLC")
      expect(user.memberships.find_by!(entity: new_entity).role).to eq("owner")
      expect(user.sessions.last.current_entity).to eq(new_entity)
      expect(response).to redirect_to(dashboard_path(entity_id: new_entity.id))
      expect(response).to have_http_status(:see_other)
    end

    it "renders unprocessable_content when params are invalid" do
      expect {
        post entities_path, params: { entity: { name: "   ", entity_type: "llc", timezone: "UTC" } }
      }.not_to change(Entity, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(CGI.unescapeHTML(response.body)).to include("Entity couldn't be saved. 1 field needs a fix.")
    end
  end

  describe "GET scoped entity routes and cross-entity isolation" do
    it "persists the last-used entity on scoped GET and isolates portfolio data between entity URLs" do
      personal_prop = create(:property, entity: personal_entity, address: "100 Personal Way")
      llc = create(:entity, name: "Blue Ridge LLC", entity_type: "llc")
      create(:membership, user: user, entity: llc, role: "owner")
      llc_prop = create(:property, entity: llc, address: "200 LLC Blvd")

      get portfolio_path(entity_id: personal_entity.id)
      expect(response.body).to include(personal_prop.address)
      expect(response.body).not_to include(llc_prop.address)

      get inbox_path(entity_id: llc.id)
      expect(response).to have_http_status(:ok)
      expect(user.sessions.last.reload.current_entity).to eq(llc)

      get entities_path
      expect(response.body).to include(llc.name)
      expect(response.body).to include("Current")

      get root_path
      expect(response).to redirect_to(dashboard_path(entity_id: llc.id))

      get portfolio_path(entity_id: llc.id)
      expect(response.body).to include(llc_prop.address)
      expect(response.body).not_to include(personal_prop.address)
    end

    it "does not update last-used entity on Turbo prefetch requests" do
      llc = create(:entity, name: "Prefetch LLC", entity_type: "llc")
      create(:membership, user: user, entity: llc, role: "owner")
      active_session = user.sessions.last
      expect(active_session.current_entity).to eq(personal_entity)

      get dashboard_path(entity_id: llc.id), headers: { "X-Sec-Purpose" => "prefetch" }
      expect(response).to have_http_status(:ok)
      expect(active_session.reload.current_entity).to eq(personal_entity)

      get dashboard_path(entity_id: llc.id), headers: { "Sec-Purpose" => "prefetch" }
      expect(response).to have_http_status(:ok)
      expect(active_session.reload.current_entity).to eq(personal_entity)
    end

    it "preserves tab isolation so switching session in another tab does not redirect writes or bookmarks" do
      personal_prop = create(:property, entity: personal_entity, address: "100 Tab One St")
      llc = create(:entity, name: "Tab Two LLC", entity_type: "llc")
      create(:membership, user: user, entity: llc, role: "owner")

      # Tab 2 visits LLC, updating the session's last-used default entity to LLC
      get dashboard_path(entity_id: llc.id)
      expect(user.sessions.last.reload.current_entity).to eq(llc)

      # Tab 1 submits forms scoped to /e/:personal_entity_id — creates still land in Personal
      # and non-GET requests do not overwrite the session's last-used entity
      expect {
        post properties_path(entity_id: personal_entity.id),
             params: { property: { address: "101 Tab One Ave", asset_type: "single_family" } }
      }.to change { personal_entity.properties.count }.by(1)
       .and change { llc.properties.count }.by(0)
      expect(user.sessions.last.reload.current_entity).to eq(llc)

      expect {
        post parties_path(entity_id: personal_entity.id),
             params: { party: { display_name: "Personal Tenant", party_type: "individual" } }
      }.to change { personal_entity.parties.count }.by(1)
       .and change { llc.parties.count }.by(0)

      uploaded_pdf = fixture_file_upload(Rails.root.join("spec/fixtures/files/receipts/202604 Zelle.pdf"), "application/pdf")
      expect {
        post source_documents_path(entity_id: personal_entity.id),
             params: { source_document: { pdf_file: uploaded_pdf } }
      }.to change { personal_entity.source_documents.count }.by(1)
       .and change { llc.source_documents.count }.by(0)

      # Bookmarked Personal property URL still renders under /e/:personal_entity_id
      get property_path(personal_prop, entity_id: personal_entity.id)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("100 Tab One St")

      # Accessing Personal property under LLC returns 404
      get property_path(personal_prop, entity_id: llc.id)
      expect(response).to have_http_status(:not_found)
    end

    it "returns not_found when visiting an entity without membership" do
      stranger_entity = create(:entity, name: "Stranger LLC")

      get portfolio_path(entity_id: stranger_entity.id)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /entities/:id/edit and PATCH /entities/:id" do
    it "updates an entity's name, type, and timezone" do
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

    it "returns not_found when editing a non-member entity" do
      stranger_entity = create(:entity, name: "Other Co")

      get edit_entity_path(stranger_entity)
      expect(response).to have_http_status(:not_found)

      patch entity_path(stranger_entity), params: { entity: { name: "Tampered", entity_type: "llc", timezone: "UTC" } }
      expect(response).to have_http_status(:not_found)
    end
  end
end
