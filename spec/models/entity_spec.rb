require "rails_helper"

RSpec.describe Entity, type: :model do
  describe "associations" do
    it { is_expected.to have_many(:memberships).dependent(:destroy) }
    it { is_expected.to have_many(:users).through(:memberships) }
    it { is_expected.to have_many(:sessions).with_foreign_key(:current_entity_id).dependent(:nullify) }
    it { is_expected.to have_many(:properties).dependent(:destroy) }
    it { is_expected.to have_many(:rentable_units).through(:properties) }
    it { is_expected.to have_many(:tenancies).through(:rentable_units) }
    it { is_expected.to have_many(:expenses).dependent(:restrict_with_error) }
    it { is_expected.to have_many(:charges).through(:tenancies) }
    it { is_expected.to have_many(:receipts).dependent(:restrict_with_error) }
    it { is_expected.to have_many(:parties).dependent(:destroy) }
    it { is_expected.to have_many(:imported_transactions).dependent(:destroy) }
    it { is_expected.to have_many(:source_documents).dependent(:destroy) }
    it { is_expected.to have_many(:accounts).dependent(:restrict_with_error) }
    it { is_expected.to have_many(:journal_entries).dependent(:restrict_with_error) }
  end

  describe "validations" do
    it { is_expected.to validate_presence_of(:name) }
    it { is_expected.to validate_presence_of(:entity_type) }

    it "validates entity_type enum values" do
      Entity::ENTITY_TYPES.each do |kind|
        expect(build(:entity, entity_type: kind)).to be_valid
      end
    end

    it "strips whitespace from name" do
      entity = build(:entity, name: "  Acme Holdings LLC  ")
      expect(entity.name).to eq("Acme Holdings LLC")
    end

    it "normalizes blank timezone to UTC and rejects invalid time zones" do
      entity = build(:entity, timezone: "   ")
      expect(entity.timezone).to eq("UTC")
      expect(entity).to be_valid

      bad = build(:entity, timezone: "Mars/Olympus_Mons")
      expect(bad).not_to be_valid
      expect(bad.errors[:timezone]).to include("is not a recognized time zone")
    end
  end

  describe "what tenants see" do
    it "shows the entity name until the landlord sets a tenant-facing name" do
      entity = build(:entity, name: "Personal")

      expect(entity.landlord_name).to eq("Personal")

      entity.tenant_facing_name = "  Evergreen Rentals  "

      expect(entity.landlord_name).to eq("Evergreen Rentals")
    end

    it "stores a blank detail as nothing, so the entity name shows again" do
      entity = build(:entity, name: "Personal", tenant_facing_name: "   ", phone_number: "")

      expect(entity.tenant_facing_name).to be_nil
      expect(entity.phone_number).to be_nil
      expect(entity.landlord_name).to eq("Personal")
    end

    it "lists the contact details the landlord filled in, address first" do
      entity = build(:entity, mailing_address: "84 Maple Avenue", email_address: "office@example.com")

      expect(entity.landlord_contact_lines).to eq([ "84 Maple Avenue", "office@example.com" ])
      expect(build(:entity).landlord_contact_lines).to eq([])
    end
  end

  describe "callbacks and helpers" do
    it "provisions chart of accounts after creation" do
      entity = create(:entity)
      expect(entity.accounts.count).to be > 0
      expect(entity.accounts.find_by(key: "cash")).to be_present
    end

    it "returns self for #accounting_entity" do
      entity = create(:entity)
      expect(entity.accounting_entity).to eq(entity)
    end

    it "increments inbox_revision" do
      entity = create(:entity)
      expect { entity.increment_inbox_revision! }.to change { entity.reload.inbox_revision }.by(1)
    end

    it "evaluates #period_closed? and #tax_year_closed? for dates, strings, and nil" do
      entity = create(:entity, books_closed_through: Date.new(2025, 12, 31))

      expect(entity.period_closed?(Date.new(2025, 12, 31))).to be(true)
      expect(entity.period_closed?("2025-06-01")).to be(true)
      expect(entity.period_closed?(Date.new(2026, 1, 1))).to be(false)
      expect(entity.period_closed?(nil)).to be(false)

      expect(entity.tax_year_closed?(2025)).to be(true)
      expect(entity.tax_year_closed?(2026)).to be(false)
      expect(entity.tax_year_closed?(nil)).to be(false)
    end
  end
end
