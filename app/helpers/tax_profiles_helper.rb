# Names the IRS Schedule E property types in plain words.
module TaxProfilesHelper
  SCHEDULE_E_PROPERTY_TYPE_LABELS = {
    "single_family_residence" => "Single-family residence",
    "multi_family_residence" => "Multi-family residence",
    "vacation_short_term_rental" => "Vacation or short-term rental",
    "commercial" => "Commercial",
    "land" => "Land",
    "self_rental" => "Self-rental",
    "other" => "Other"
  }.freeze

  def schedule_e_property_type_label(type)
    SCHEDULE_E_PROPERTY_TYPE_LABELS.fetch(type.to_s) { type.to_s.humanize }
  end

  # Lists the types for a select. Each label leads with the type's code from
  # box 1b of the IRS form, so a choice can be checked against the paper form.
  def schedule_e_property_type_options
    PropertyTaxProfile::IRS_CODE_MAP.map do |type, code|
      [ "#{code} · #{schedule_e_property_type_label(type)}", type ]
    end
  end
end
