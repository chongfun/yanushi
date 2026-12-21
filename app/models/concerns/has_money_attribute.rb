module HasMoneyAttribute
  def self.included(base)
    base.extend(ClassMethods)
    base.validate(:validate_money_attributes)
  end

  module ClassMethods
    def money_attribute(name, column: :"#{name}_cents", allow_negative: false, allow_zero: false, zero_as_nil: false, nil_default: nil)
      attr_sym = name.to_sym
      col_sym = column.to_sym

      attr_accessor :"raw_#{attr_sym}"

      define_method(attr_sym) do
        this = self # : untyped
        this.send(:read_money_attribute, attr_sym, col_sym, zero_as_nil: zero_as_nil, nil_default: nil_default)
      end

      define_method(:"#{attr_sym}=") do |value|
        this = self # : untyped
        this.send(:write_money_attribute, attr_sym, col_sym, value, allow_negative: allow_negative, allow_zero: allow_zero)
      end

      define_method(:"formatted_#{attr_sym}") do
        this = self # : untyped
        this.send(:format_money_attribute, attr_sym, col_sym)
      end
    end
  end

  private

    def read_money_attribute(_attr_sym, col_sym, zero_as_nil:, nil_default:)
      cents = public_send(col_sym)
      return nil_default if cents.nil? || (zero_as_nil && cents.zero?)

      BigDecimal(cents.to_s) / 100
    end

    def write_money_attribute(attr_sym, col_sym, value, allow_negative:, allow_zero:)
      public_send(:"raw_#{attr_sym}=", value.presence)
      errors_map = money_parse_errors_map

      if value.nil? || (value.is_a?(String) && value.strip.empty?)
        errors_map.delete(attr_sym)
        public_send(:"#{col_sym}=", nil)
        return
      end

      result = MoneyParser.parse_cents(value, allow_negative: allow_negative, allow_zero: allow_zero)
      if result.invalid?
        errors_map[attr_sym] = result.error
        public_send(:"#{col_sym}=", nil)
      else
        errors_map.delete(attr_sym)
        public_send(:"#{col_sym}=", result.cents)
      end
    end

    def format_money_attribute(attr_sym, col_sym)
      raw_val = public_send(:"raw_#{attr_sym}")
      return raw_val if raw_val.present?
      return nil if public_send(attr_sym).nil?

      MoneyParser.format_dollars(public_send(col_sym))
    end

    def money_parse_errors_map
      @money_parse_errors_map ||= {} # : Hash[Symbol, String?]
    end

    def validate_money_attributes
      money_parse_errors_map.each do |attr, error_msg|
        errors.add(attr, error_msg) if error_msg.present?
      end
    end
end
