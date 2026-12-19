module SettingsHelper
  def settings_time_zone_options(selected_timezone)
    us_zones = ActiveSupport::TimeZone.us_zones
    other_zones = ActiveSupport::TimeZone.all - us_zones

    options = [] # : Array[[ String, String ]]
    standard_names = ActiveSupport::TimeZone.all.map(&:name)

    if selected_timezone.present? && !standard_names.include?(selected_timezone)
      resolved = ActiveSupport::TimeZone[selected_timezone]
      if resolved
        options << [ "(GMT#{resolved.formatted_offset}) #{selected_timezone}", selected_timezone ]
      end
    end

    us_zones.each { |z| options << [ z.to_s, z.name ] }
    other_zones.each { |z| options << [ z.to_s, z.name ] }

    options_for_select(options, selected_timezone)
  end
end
