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

      dup = build(:membership, user: user, entity: entity, role: "manager")
      expect(dup).not_to be_valid
      expect(dup.errors[:user_id]).to include("has already been taken")
    end
  end

  describe "role capability helpers" do
    it "grants write and management capabilities to owner" do
      membership = build(:membership, role: "owner")
      expect(membership.can_write?).to be(true)
      expect(membership.read_only?).to be(false)
      expect(membership.can_manage_entity?).to be(true)
    end

    it "grants write but not management capabilities to manager" do
      membership = build(:membership, role: "manager")
      expect(membership.can_write?).to be(true)
      expect(membership.read_only?).to be(false)
      expect(membership.can_manage_entity?).to be(false)
    end

    it "restricts accountant_read_only to read-only access" do
      membership = build(:membership, role: "accountant_read_only")
      expect(membership.can_write?).to be(false)
      expect(membership.read_only?).to be(true)
      expect(membership.can_manage_entity?).to be(false)
    end
  end
end
