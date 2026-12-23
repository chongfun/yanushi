# Reads a date from a form field, a query string, or Ruby code. The counterpart
# of MoneyParser for dates.
class DateParser
  # Returns nil for a blank or unreadable value. Callers decide what that means.
  def self.parse(value)
    return nil if value.blank?
    return value.to_date if value && !value.is_a?(String) && value.respond_to?(:to_date)

    Date.parse(value.to_s)
  rescue ArgumentError
    nil
  end
end
