require "rails_helper"

RSpec.describe User, type: :model do
  describe "associations" do
    it { is_expected.to have_many(:sessions).dependent(:destroy) }
    it { is_expected.to have_many(:properties).dependent(:destroy) }
    it { is_expected.to have_many(:rentable_units).through(:properties) }
    it { is_expected.to have_many(:tenancies).through(:rentable_units) }
    it { is_expected.to have_many(:expenses).through(:properties) }
    it { is_expected.to have_many(:charges).through(:tenancies) }
    it { is_expected.to have_many(:receipts).dependent(:restrict_with_error) }
    it { is_expected.to have_many(:parties).dependent(:destroy) }
    it { is_expected.to have_many(:imported_transactions).dependent(:destroy) }
    it { is_expected.to have_many(:source_documents).dependent(:destroy) }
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

  describe "#accounting_user" do
    it "returns self" do
      user = create(:user)
      expect(user.accounting_user).to eq(user)
    end
  end
end
