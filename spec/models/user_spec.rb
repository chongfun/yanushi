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

  describe "email normalization" do
    it "downcases and strips email" do
      user = User.new(email: " DOWNCASED@EXAMPLE.COM ")
      expect(user.email).to eq("downcased@example.com")
    end
  end

  describe "timezone validation" do
    it "accepts valid UTC, Rails, and IANA time zones" do
      %w[UTC America/Los_Angeles].each do |tz|
        expect(build(:user, timezone: tz)).to be_valid
      end
      expect(build(:user, timezone: "Pacific Time (US & Canada)")).to be_valid
    end

    it "normalizes blank timezone to UTC" do
      user = build(:user, timezone: "   ")
      expect(user.timezone).to eq("UTC")
      expect(user).to be_valid
    end

    it "rejects unrecognized time zones" do
      user = build(:user, timezone: "Mars/Olympus_Mons")
      expect(user).not_to be_valid
      expect(user.errors[:timezone]).to include("is not a recognized time zone")
    end
  end

  describe "default entity provisioning" do
    it "creates a Personal individual entity and owner membership on user creation" do
      user = create(:user, timezone: "America/Los_Angeles")
      entity = user.default_entity

      expect(entity).to be_present
      expect(entity.name).to eq("Personal")
      expect(entity.entity_type).to eq("individual")
      expect(entity.timezone).to eq("America/Los_Angeles")
      expect(user.memberships.find_by!(entity: entity).role).to eq("owner")
    end
  end
end
