module ImportedTransactions
  class VendorRuleResolver
    Result = Data.define(:rule, :vendor_name, :matched_property_id, :matched_rentable_unit_id, :suggested_expense_kind, :status)

    def self.call(entity:, text:)
      new(entity: entity, text: text).call
    end

    def initialize(entity:, text:)
      @entity = entity
      @text = text.to_s
    end

    def call
      return unmatched_result if text.blank?

      matched_rule = entity.vendor_rules.ordered_for_matching.find { |rule| rule.matches?(text) }
      return unmatched_result unless matched_rule

      Result.new(
        rule: matched_rule,
        vendor_name: matched_rule.vendor_name,
        matched_property_id: matched_rule.property_id,
        matched_rentable_unit_id: matched_rule.rentable_unit_id,
        suggested_expense_kind: matched_rule.expense_kind,
        status: matched_rule.property_id.present? ? "matched" : "unmatched"
      )
    end

    private

      attr_reader :entity, :text

      def unmatched_result
        Result.new(
          rule: nil,
          vendor_name: nil,
          matched_property_id: nil,
          matched_rentable_unit_id: nil,
          suggested_expense_kind: nil,
          status: "unmatched"
        )
      end
  end
end
