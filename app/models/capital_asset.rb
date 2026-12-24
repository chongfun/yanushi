class CapitalAsset < ApplicationRecord
  DEFAULT_RECOVERY_TENTHS = {
    "residential_building" => 275,
    "commercial_building" => 390,
    "land_improvement" => 150,
    "appliance_equipment" => 50,
    "furniture_fixtures" => 70,
    "other" => 150
  }.freeze

  ASSET_CLASSES = DEFAULT_RECOVERY_TENTHS.keys.freeze

  ASSET_CLASS_LABELS = {
    "residential_building" => "Residential building (27.5 yr)",
    "commercial_building" => "Commercial building (39 yr)",
    "land_improvement" => "Land improvement (15 yr)",
    "appliance_equipment" => "Appliances & equipment (5 yr)",
    "furniture_fixtures" => "Furniture & fixtures (7 yr)",
    "other" => "Other depreciable asset"
  }.freeze

  IMMUTABLE_POSTED_ATTRIBUTES = %w[
    entity_id
    property_id
    rentable_unit_id
    payment_account_id
    description
    asset_class
    placed_in_service_on
    cost_cents
    land_basis_cents
    depreciable_basis_cents
    recovery_years_tenths
    vendor_name
    external_reference
  ].freeze

  belongs_to :entity
  belongs_to :property
  belongs_to :rentable_unit, optional: true
  belongs_to :payment_account, class_name: "Account"
  belongs_to :superseded_by, class_name: "CapitalAsset", optional: true

  has_one :superseded_asset, class_name: "CapitalAsset", foreign_key: :superseded_by_id, dependent: :nullify
  has_many :depreciation_entries, -> { order(:tax_year, :id) }, dependent: :restrict_with_error, inverse_of: :capital_asset
  has_many :journal_entries, as: :source, dependent: :restrict_with_error

  normalizes :description, with: ->(d) { d.to_s.strip }
  normalizes :vendor_name, with: ->(v) { v.to_s.strip.presence }
  normalizes :external_reference, with: ->(r) { r.to_s.strip.presence }

  validates :description, presence: true
  validates :asset_class, presence: true, inclusion: { in: ASSET_CLASSES }
  validates :placed_in_service_on, presence: true
  validates :cost_cents, presence: true, numericality: { only_integer: true, greater_than: 0, allow_nil: true }
  validates :land_basis_cents, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 0, allow_nil: true }
  validates :depreciable_basis_cents, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 0, allow_nil: true }
  validates :recovery_years_tenths, presence: true, numericality: { only_integer: true, greater_than: 0, allow_nil: true }

  before_validation :assign_defaults
  before_validation :assign_default_payment_account, on: :create

  validate :validate_basis_math
  validate :validate_disposal_order
  validate :validate_property_and_unit_ownership
  validate :validate_payment_account_for_asset
  validate :validate_superseded_by_same_entity
  validate :prevent_mutation_after_posting, on: :update
  before_destroy :prevent_destroy_if_posted, prepend: true

  scope :active, -> { where(voided_at: nil) }
  scope :voided, -> { where.not(voided_at: nil) }
  scope :posted, -> { where.not(posted_at: nil) }

  def accounting_entity
    entity || property&.entity
  end

  def posted?
    posted_at.present?
  end

  def voided?
    voided_at.present?
  end

  def active?
    voided_at.nil?
  end

  def superseded?
    superseded_by_id.present?
  end

  def asset_class_label
    ASSET_CLASS_LABELS[asset_class] || asset_class.to_s.titleize
  end

  def recovery_years_display
    tenths = recovery_years_tenths.to_i
    (tenths % 10).zero? ? (tenths / 10).to_s : format("%.1f", tenths / 10.0)
  end

  def accumulated_depreciation_cents
    if depreciation_entries.loaded?
      depreciation_entries.select(&:active?).sum(&:amount_cents)
    else
      depreciation_entries.active.sum(:amount_cents).to_i
    end
  end

  def remaining_basis_cents
    [ depreciable_basis_cents.to_i - accumulated_depreciation_cents, 0 ].max
  end

  def estimated_annual_depreciation_cents(tax_year)
    return 0 if voided? || placed_in_service_on.nil? || placed_in_service_on.year > tax_year

    disp = disposed_on
    return 0 if disp && disp.year < tax_year

    basis = depreciable_basis_cents.to_i
    tenths = recovery_years_tenths.to_i
    return 0 if basis <= 0 || tenths <= 0

    full_year = (basis * 10.0 / tenths).round
    start_month = placed_in_service_on.year == tax_year ? placed_in_service_on.month - 0.5 : 0.0
    end_month = (disp && disp.year == tax_year) ? disp.month - 0.5 : 12.0
    months = [ end_month - start_month, 0.0 ].max
    estimated = (full_year * months / 12.0).round

    [ estimated, remaining_basis_cents ].min
  end

  private

    def assign_defaults
      self.entity ||= property&.entity
      self.land_basis_cents ||= 0
      self.depreciable_basis_cents ||= (cost_cents.to_i - land_basis_cents.to_i) if cost_cents.present?
      self.recovery_years_tenths ||= DEFAULT_RECOVERY_TENTHS[asset_class]
    end

    def assign_default_payment_account
      self.payment_account ||= accounting_entity&.default_operating_account
    end

    def validate_basis_math
      return unless cost_cents.present? && depreciable_basis_cents.present? && land_basis_cents.present?

      if land_basis_cents.to_i + depreciable_basis_cents.to_i > cost_cents.to_i
        errors.add(:depreciable_basis_cents, "plus land basis cannot exceed cost basis")
      end
    end

    def validate_disposal_order
      disp = disposed_on
      return unless disp && placed_in_service_on

      if disp < placed_in_service_on
        errors.add(:disposed_on, "cannot be before placed-in-service date")
      end
    end

    def validate_property_and_unit_ownership
      if (prop = property) && (owner = accounting_entity) && prop.entity_id != owner.id
        errors.add(:property, "must belong to the same entity")
      end

      if (unit = rentable_unit) && property_id.present? && unit.property_id != property_id
        errors.add(:rentable_unit, "must belong to the selected property")
      end
    end

    def validate_payment_account_for_asset
      return unless (acct = payment_account)

      owner = accounting_entity
      if owner && acct.entity_id != owner.id
        errors.add(:payment_account, "must belong to the asset entity")
      elsif !acct.expense_payment_source?
        errors.add(:payment_account, "must be a financial or escrow payment account")
      elsif new_record? && !acct.active?
        errors.add(:payment_account, "must be active")
      end
    end

    def validate_superseded_by_same_entity
      sup = superseded_by
      if sup && sup.entity_id != entity_id
        errors.add(:superseded_by, "must belong to the same entity")
      end
    end

    def prevent_mutation_after_posting
      return unless posted_at_was.present?

      if will_save_change_to_attribute?(:voided_at)
        errors.add(:voided_at, "cannot be modified directly; use CapitalAssets::VoidService")
      end
      if will_save_change_to_attribute?(:posted_at)
        errors.add(:posted_at, "cannot be modified once posted")
      end
      if will_save_change_to_attribute?(:superseded_by_id)
        errors.add(:superseded_by_id, "cannot be modified directly")
      end

      IMMUTABLE_POSTED_ATTRIBUTES.each do |attr|
        if will_save_change_to_attribute?(attr)
          errors.add(attr.to_sym, "cannot be modified after capital asset is posted")
        end
      end
    end

    def prevent_destroy_if_posted
      if posted? || journal_entries.exists?
        errors.add(:base, "Cannot delete a posted capital asset. Void it instead.")
        throw(:abort)
      end
    end
end
