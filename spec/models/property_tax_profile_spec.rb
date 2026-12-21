require "rails_helper"

RSpec.describe PropertyTaxProfile, type: :model do
  let(:property) { create(:property) }

  describe "associations and validations" do
    subject { build(:property_tax_profile, property: property) }

    it { is_expected.to belong_to(:property) }
    it { is_expected.to validate_presence_of(:tax_year) }
    it { is_expected.to validate_presence_of(:schedule_e_property_type) }
    it { is_expected.to validate_numericality_of(:tax_year).only_integer.is_greater_than_or_equal_to(1901).is_less_than_or_equal_to(2099) }
    it { is_expected.to validate_uniqueness_of(:tax_year).scoped_to(:property_id) }

    it "rejects tax years outside the supported 1901..2099 range" do
      expect(build(:property_tax_profile, property: property, tax_year: 1900)).not_to be_valid
      expect(build(:property_tax_profile, property: property, tax_year: 2100)).not_to be_valid
      expect(build(:property_tax_profile, property: property, tax_year: 2025)).to be_valid
    end

    it "validates that other_description is required when schedule_e_property_type is other" do
      profile = build(:property_tax_profile, property: property, schedule_e_property_type: "other", other_description: nil)
      expect(profile).not_to be_valid
      expect(profile.errors[:other_description]).to be_present

      profile.other_description = "Storage unit"
      expect(profile).to be_valid
    end

    it "validates that other_description must be blank when schedule_e_property_type is not other" do
      profile = build(:property_tax_profile, property: property, schedule_e_property_type: "single_family_residence", other_description: "Extra text")
      expect(profile).not_to be_valid
      expect(profile.errors[:other_description]).to be_present

      profile.other_description = nil
      expect(profile).to be_valid
    end

    it "normalizes other_description by stripping whitespace" do
      profile = create(:property_tax_profile, :other, property: property, other_description: "  Warehouse  ")
      expect(profile.other_description).to eq("Warehouse")
    end
  end

  describe "#schedule_e_code and #schedule_e_code_description" do
    it "maps semantic property types to IRS codes" do
      mappings = {
        "single_family_residence" => [ 1, "1 — Single-Family Residence" ],
        "multi_family_residence" => [ 2, "2 — Multi-Family Residence" ],
        "vacation_short_term_rental" => [ 3, "3 — Vacation / Short-Term Rental" ],
        "commercial" => [ 4, "4 — Commercial" ],
        "land" => [ 5, "5 — Land" ],
        "self_rental" => [ 7, "7 — Self-Rental" ],
        "other" => [ 8, "8 — Other: Storage facility" ]
      }

      mappings.each do |kind, (expected_code, expected_desc)|
        profile = build(
          :property_tax_profile,
          property: property,
          schedule_e_property_type: kind,
          other_description: (kind == "other" ? "Storage facility" : nil)
        )
        expect(profile.schedule_e_code).to eq(expected_code)
        expect(profile.schedule_e_code_description).to eq(expected_desc)
      end
    end

    it "rejects unsupported royalties property type" do
      profile = build(:property_tax_profile, property: property, schedule_e_property_type: "royalties")
      expect(profile).not_to be_valid
      expect(profile.errors[:schedule_e_property_type]).to be_present
    end

    it "provides fallback code and description when type is unrecognized or description blank" do
      profile = build(:property_tax_profile, property: property, schedule_e_property_type: nil)
      expect(profile.schedule_e_code).to eq(8)
      expect(profile.schedule_e_code_description).to eq("8 — Other")

      profile_other = build(:property_tax_profile, property: property, schedule_e_property_type: "other", other_description: nil)
      expect(profile_other.schedule_e_code_description).to eq("8 — Other")
    end

    it "returns accounting_entity from associated property" do
      profile = build(:property_tax_profile, property: property)
      expect(profile.accounting_entity).to eq(property.entity)

      orphan_profile = build(:property_tax_profile, property: nil)
      expect(orphan_profile.accounting_entity).to be_nil
    end
  end

  describe "Property#tax_profile_for and year isolation" do
    it "retrieves the specific profile for a tax year" do
      profile2025 = create(:property_tax_profile, property: property, tax_year: 2025, schedule_e_property_type: "single_family_residence")
      profile2026 = create(:property_tax_profile, property: property, tax_year: 2026, schedule_e_property_type: "commercial")

      expect(property.tax_profile_for(2025)).to eq(profile2025)
      expect(property.tax_profile_for(2026)).to eq(profile2026)
      expect(property.tax_profile_for(2027)).to be_nil
    end

    it "preserves physical asset_type independently of tax profile" do
      expect(property.asset_type).to be_present
      orig_asset_type = property.asset_type

      create(:property_tax_profile, property: property, tax_year: 2026, schedule_e_property_type: "commercial")
      expect(property.reload.asset_type).to eq(orig_asset_type)
    end
  end

  describe "accounting period lock enforcement" do
    it "blocks creating, updating, and destroying tax profiles for a closed tax year" do
      profile = create(:property_tax_profile, property: property, tax_year: 2025, schedule_e_property_type: "single_family_residence")
      property.entity.update!(books_closed_through: Date.new(2025, 12, 31))

      new_profile = build(:property_tax_profile, property: create(:property, entity: property.entity), tax_year: 2025)
      expect(new_profile).not_to be_valid
      expect(new_profile.errors[:base].join).to include("Tax year 2025 is closed")

      expect(profile.update(schedule_e_property_type: "commercial")).to be(false)
      expect(profile.errors[:base].join).to include("Tax year 2025 is closed")

      expect {
        expect(profile.destroy).to be(false)
      }.not_to change(described_class, :count)
      expect(profile.errors[:base].join).to include("Tax year 2025 is closed")

      open_profile = create(:property_tax_profile, property: property, tax_year: 2026)
      expect(open_profile.update(schedule_e_property_type: "commercial")).to be(true)
      expect {
        expect(open_profile.destroy).to be_truthy
      }.to change(described_class, :count).by(-1)

      orphan = described_class.new(tax_year: 2025, schedule_e_property_type: "commercial")
      expect(orphan).not_to be_valid
      expect(orphan.destroy).to eq(orphan)
    end

    it "re-checks the locked entity on save and destroy when the in-memory entity is stale" do
      profile = create(:property_tax_profile, property: property, tax_year: 2025, schedule_e_property_type: "single_family_residence")
      stale_property = Property.includes(:entity).find(property.id)
      expect(stale_property.entity.books_closed_through).to be_nil

      Entity.where(id: property.entity_id).update_all(books_closed_through: Date.new(2025, 12, 31))

      new_profile = described_class.new(
        property: create(:property, entity: stale_property.entity),
        tax_year: 2025,
        schedule_e_property_type: "commercial"
      )
      expect(new_profile.save).to be(false)
      expect(new_profile.errors[:base].join).to include("Tax year 2025 is closed")

      stale_profile = described_class.find(profile.id)
      allow(stale_profile).to receive(:accounting_entity).and_return(stale_property.entity)

      expect(stale_profile.update(schedule_e_property_type: "commercial")).to be(false)
      expect(stale_profile.errors[:base].join).to include("Tax year 2025 is closed")
      expect(profile.reload.schedule_e_property_type).to eq("single_family_residence")

      expect {
        expect(stale_profile.destroy).to be(false)
      }.not_to change(described_class, :count)
      expect(stale_profile.errors[:base].join).to include("Tax year 2025 is closed")
    end
  end

  describe "rental days, personal use days, QJV, and mixed-use warning" do
    it "validates non-negative integers up to days_in_tax_year including leap years" do
      profile = build(:property_tax_profile, property: property, tax_year: 2025, fair_rental_days: 300, personal_use_days: 65, qjv: true)
      expect(profile).to be_valid
      expect(profile.days_in_tax_year).to eq(365)

      profile.personal_use_days = 66
      expect(profile).not_to be_valid
      expect(profile.errors[:personal_use_days].join).to include("cannot exceed 365 days in 2025")

      leap_profile = build(:property_tax_profile, property: property, tax_year: 2024, fair_rental_days: 366, personal_use_days: 0)
      expect(leap_profile.days_in_tax_year).to eq(366)
      expect(leap_profile).to be_valid

      leap_profile.personal_use_days = 1
      expect(leap_profile).not_to be_valid

      neg = build(:property_tax_profile, property: property, tax_year: 2025, fair_rental_days: -1)
      expect(neg).not_to be_valid
    end

    it "flags #mixed_use_warning? per IRC §280A thresholds (14 days or >10% of rental days)" do
      expect(build(:property_tax_profile, property: property, fair_rental_days: 300, personal_use_days: 14).mixed_use_warning?).to be(false)
      expect(build(:property_tax_profile, property: property, fair_rental_days: 300, personal_use_days: 15).mixed_use_warning?).to be(true)
      expect(build(:property_tax_profile, property: property, fair_rental_days: 100, personal_use_days: 11).mixed_use_warning?).to be(true)
      expect(build(:property_tax_profile, property: property, fair_rental_days: 100, personal_use_days: 10).mixed_use_warning?).to be(false)
      expect(build(:property_tax_profile, property: property, fair_rental_days: nil, personal_use_days: nil).mixed_use_warning?).to be(false)
    end
  end
end
