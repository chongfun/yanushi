require "rails_helper"

RSpec.describe User, type: :model do
  describe "associations" do
    it { is_expected.to have_many(:sessions).dependent(:destroy) }
    it { is_expected.to have_many(:memberships).dependent(:destroy) }
    it { is_expected.to have_many(:entities).through(:memberships) }
  end

  describe "validations" do
    subject { build(:user) }

    it { is_expected.to validate_presence_of(:email) }
    it { is_expected.to validate_uniqueness_of(:email).case_insensitive }
    it { is_expected.to validate_presence_of(:password_digest) }
  end

  describe "password length" do
    it "applies the minimum only when a password is set" do
      expect(build(:user, password: "short12")).not_to be_valid
      expect(build(:user, password: "exactly8")).to be_valid

      user = create(:user)
      user.update_column(:password_digest, BCrypt::Password.create("short"))
      existing = User.find(user.id)

      expect(User.authenticate_by(email: existing.email, password: "short")).to eq(existing)
      expect(existing.update(email: "renamed@example.com")).to be(true)
      expect(existing.update(password: "tiny")).to be(false)
      expect(existing.errors.full_messages).to eq([ "Password must be at least 8 characters" ])
    end
  end

  describe "email normalization" do
    it "downcases and strips email" do
      user = User.new(email: " DOWNCASED@EXAMPLE.COM ")
      expect(user.email).to eq("downcased@example.com")
    end
  end

  describe "default entity provisioning and ordering" do
    it "creates a Personal individual entity in UTC with an owner membership on user creation" do
      user = create(:user)
      entity = user.default_entity

      expect(entity).to be_present
      expect(entity.name).to eq("Personal")
      expect(entity.entity_type).to eq("individual")
      expect(entity.timezone).to eq("UTC")
      expect(user.memberships.find_by!(entity: entity).role).to eq("owner")
    end

    it "orders default_entity deterministically by membership creation order" do
      user = create(:user)
      personal = user.default_entity
      second_entity = create(:entity, name: "Second LLC", entity_type: "llc")
      create(:membership, user: user, entity: second_entity, role: "owner")

      expect(user.default_entity).to eq(personal)
    end
  end

  describe "ledger orphan protection on destroy" do
    it "prevents deleting a user who is the sole owner of an entity" do
      user = create(:user)

      expect {
        expect(user.destroy).to be(false)
      }.not_to change(User, :count)
      expect(user.errors[:base]).to include("Cannot delete user who is the sole owner of an entity")
    end

    it "allows deleting a user when all owned entities have another owner" do
      user = create(:user)
      entity = user.default_entity
      co_owner = create(:user)
      create(:membership, user: co_owner, entity: entity, role: "owner")

      expect {
        expect(user.destroy).to be_truthy
      }.to change(User, :count).by(-1)
      expect(entity.memberships.where(user: co_owner, role: "owner")).to exist
    end
  end
end
