require "rails_helper"

RSpec.describe "Inbox revision", type: :request do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }

  describe "GET /inbox/revision" do
    context "when signed in" do
      before { sign_in_as(user) }

      it "answers nothing when the page shows the current revision" do
        get inbox_revision_path(revision: entity.inbox_revision)

        expect(response).to have_http_status(:no_content)
        expect(response.body).to be_empty
      end

      it "answers nothing when the page is ahead of what this request read" do
        get inbox_revision_path(revision: entity.inbox_revision + 1)

        expect(response).to have_http_status(:no_content)
      end

      it "tells a page that is behind to reload itself" do
        shown = entity.inbox_revision
        entity.increment_inbox_revision!

        get inbox_revision_path(revision: shown)

        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
        stream = Nokogiri::HTML.fragment(response.body).at_css("turbo-stream")
        expect(stream["action"]).to eq("replace")
        expect(stream["target"]).to eq("inbox_sync")
        target = Nokogiri::HTML.fragment(stream.at_css("template").inner_html).at_css("#inbox_sync")
        expect(target["data-controller"]).to eq("inbox-sync")
        expect(target["data-inbox-sync-stale-recovery-value"]).to eq("true")
        expect(target["data-inbox-sync-revision-value"]).to eq((shown + 1).to_s)
      end

      it "rejects a request without a whole number revision" do
        get inbox_revision_path
        expect(response).to have_http_status(:bad_request)

        get inbox_revision_path(revision: "soon")
        expect(response).to have_http_status(:bad_request)
      end

      it "does not answer for an entity the landlord is not a member of" do
        other = create(:user).default_entity
        other.increment_inbox_revision!

        get inbox_revision_path(entity_id: other.id, revision: 0)

        expect(response).to have_http_status(:not_found)
      end
    end

    it "sends a signed out visitor to sign in" do
      get inbox_revision_path(entity_id: entity.id, revision: 0)

      expect(response).to redirect_to(new_session_path)
    end
  end

  describe "the Inbox page" do
    before { sign_in_as(user) }

    it "wraps its stream source in the catch-up controller, with the revision it shows" do
      get inbox_path

      page = Nokogiri::HTML(response.body)
      wrapper = page.at_css("[data-controller='inbox-catch-up']")
      expect(wrapper["data-inbox-catch-up-url-value"]).to eq(inbox_revision_path)
      expect(wrapper.at_css("turbo-cable-stream-source")["channel"]).to eq("EntityInboxChannel")
      sync = page.at_css("#inbox_sync")
      expect(sync["data-inbox-sync-revision-value"]).to eq(entity.reload.inbox_revision.to_s)
      expect(sync["data-inbox-sync-stale-recovery-value"]).to be_nil
    end
  end
end
