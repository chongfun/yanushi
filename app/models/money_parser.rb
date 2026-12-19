class MoneyParser
  class Result < Data.define(:cents, :error)
    def valid?
      error.nil?
    end

    def invalid?
      !valid?
    end
  end

  STRICT_NUMBER_PATTERN = /\A-?(?:\d+(?:\.\d+)?|\.\d+)\z/
  GROUPED_COMMA_PATTERN = /\A-?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?\z/

  def self.parse_cents(value, allow_negative: false, allow_zero: true)
    return Result.new(cents: nil, error: nil) if blank_value?(value)

    cents, error = if value.is_a?(Numeric)
      parse_numeric(value)
    else
      parse_string(value.to_s)
    end
    return Result.new(cents: nil, error: error) if error || cents.nil?

    validate_bounds(cents, allow_negative: allow_negative, allow_zero: allow_zero)
  end

  def self.resolve_cents(amount_cents: nil, amount: nil, allow_negative: false, allow_zero: false, required: true)
    if !blank_value?(amount_cents)
      unless amount_cents.is_a?(Integer)
        return Result.new(cents: nil, error: "is not a valid number")
      end

      return validate_bounds(amount_cents, allow_negative: allow_negative, allow_zero: allow_zero)
    end

    if !blank_value?(amount)
      return parse_cents(amount, allow_negative: allow_negative, allow_zero: allow_zero)
    end

    Result.new(cents: nil, error: required ? "is required" : nil)
  end

  def self.format_dollars(cents)
    return nil if cents.nil?

    format("%.2f", BigDecimal(cents.to_s) / 100)
  end

  def self.blank_value?(value)
    value.nil? || (value.is_a?(String) && value.strip.empty?)
  end
  private_class_method :blank_value?

  def self.parse_numeric(value)
    if value.respond_to?(:finite?) && !value.finite?
      return [ nil, "is not a valid number" ]
    end

    dec = value.is_a?(BigDecimal) ? value : BigDecimal(value.to_s)
    scaled = dec * 100
    return [ nil, "cannot have fractional cents" ] if scaled != scaled.truncate

    [ scaled.to_i, nil ]
  rescue ArgumentError
    [ nil, "is not a valid number" ]
  end
  private_class_method :parse_numeric

  def self.parse_string(raw_input)
    raw = raw_input.strip
    normalized = raw.sub(/\A(-)\s*\$\s*/, '\1').sub(/\A\$\s*(-?)\s*/, '\1')

    if normalized.include?(",") && !normalized.match?(GROUPED_COMMA_PATTERN)
      return [ nil, "is not a valid number" ]
    end

    num_str = normalized.delete(",")
    return [ nil, "is not a valid number" ] unless num_str.match?(STRICT_NUMBER_PATTERN)

    if num_str.include?(".")
      decimals = num_str.split(".", 2).last.to_s
      if decimals.length > 2 && decimals[2..].to_i != 0
        return [ nil, "cannot have fractional cents" ]
      end
    end

    [ (BigDecimal(num_str) * 100).round.to_i, nil ]
  rescue ArgumentError
    [ nil, "is not a valid number" ]
  end
  private_class_method :parse_string

  def self.validate_bounds(cents, allow_negative:, allow_zero:)
    if !allow_negative && cents.negative?
      msg = allow_zero ? "must be greater than or equal to 0" : "must be greater than 0"
      return Result.new(cents: nil, error: msg)
    end

    if !allow_zero && cents <= 0
      return Result.new(cents: nil, error: "must be greater than 0")
    end

    Result.new(cents: cents, error: nil)
  end
  private_class_method :validate_bounds
end
