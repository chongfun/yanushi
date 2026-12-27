require "rails_helper"

RSpec.describe Membership, type: :model do
  describe "associations and validations" do
    it { is_expected.to belong_to(:user) }
    it { is_expected.to belong_to(:entity) }
    it { is_expected.to validate_presence_of(:role) }

    it "enforces uniqueness of user scoped to entity" do
      user = create(:user)
      entity = create(:entity)
      create(:membership, user: user, entity: entity, role: "owner")

      dup = build(:membership, user: user, entity: entity, role: "owner")
      expect(dup).not_to be_valid
      expect(dup.errors[:user_id]).to include("has already been taken")
    end

    it "only allows owner role" do
      membership = build(:membership, role: "manager")
      expect(membership).not_to be_valid
      expect(membership.errors[:role]).to be_present
    end
  end

  describe "last owner protection and ActionCable disconnect" do
    it "prevents destroying the last owner membership of an entity" do
      user = create(:user)
      membership = user.memberships.first!

      expect {
        expect(membership.destroy).to be(false)
      }.not_to change(Membership, :count)
      expect(membership.errors[:base]).to include("Cannot remove the last owner of an entity")
    end

    it "allows removing one owner when another owner remains and disconnects ActionCable subscriptions" do
      user1 = create(:user)
      user2 = create(:user)
      entity = user1.default_entity
      m2 = create(:membership, user: user2, entity: entity, role: "owner")
      session2 = create(:session, user: user2)

      remote_connections = instance_double(ActionCable::RemoteConnections)
      allow(ActionCable.server).to receive(:remote_connections).and_return(remote_connections)
      scoped = instance_double(ActionCable::RemoteConnections::RemoteConnection)
      expect(remote_connections).to receive(:where).with(current_user: user2, current_session: session2).and_return(scoped)
      expect(scoped).to receive(:disconnect)

      expect {
        expect(m2.destroy).to be_truthy
      }.to change(Membership, :count).by(-1)
    end

    it "logs and still destroys membership when ActionCable disconnect fails" do
      user1 = create(:user)
      user2 = create(:user)
      entity = user1.default_entity
      m2 = create(:membership, user: user2, entity: entity, role: "owner")
      create(:session, user: user2)

      allow(ActionCable.server).to receive(:remote_connections).and_raise(StandardError, "cable down")
      expect(Rails.logger).to receive(:error).with(/Failed to disconnect ActionCable subscriptions for membership #{m2.id}/)

      expect {
        expect(m2.destroy).to be_truthy
      }.to change(Membership, :count).by(-1)
    end

    it "allows cascading membership destruction when destroying the entity itself" do
      entity = create(:entity)
      user = create(:user)
      create(:membership, user: user, entity: entity, role: "owner")
      Account.where(entity_id: entity.id).delete_all
      entity.accounts.reload

      expect { entity.destroy! }.to change(Membership, :count).by(-1)
    end
  end
end
