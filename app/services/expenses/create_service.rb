module Expenses
  class CreateService
    def self.call(
      entity: nil,
      property: nil,
      expense_kind: nil,
      paid_on:,
      payment_account: nil,
      payment_account_id: nil,
      amount_cents: nil,
      amount: nil,
      rentable_unit: nil,
      vendor_name: nil,
      external_reference: nil,
      description: nil,
      lines: nil
    )
      new(
        entity: entity,
        property: property,
        expense_kind: expense_kind,
        paid_on: paid_on,
        payment_account: payment_account,
        payment_account_id: payment_account_id,
        amount_cents: amount_cents,
        amount: amount,
        rentable_unit: rentable_unit,
        vendor_name: vendor_name,
        external_reference: external_reference,
        description: description,
        lines: lines
      ).call
    end

    def initialize(
      entity: nil,
      property: nil,
      expense_kind: nil,
      paid_on:,
      payment_account: nil,
      payment_account_id: nil,
      amount_cents: nil,
      amount: nil,
      rentable_unit: nil,
      vendor_name: nil,
      external_reference: nil,
      description: nil,
      lines: nil
    )
      @entity = entity
      @property = property
      @expense_kind = expense_kind.to_s.presence
      @raw_paid_on = paid_on
      @payment_account = payment_account
      @payment_account_id = payment_account_id
      @raw_amount_cents = amount_cents
      @raw_amount = amount
      @rentable_unit = rentable_unit
      @raw_vendor_name = vendor_name.to_s.strip.presence
      @raw_external_reference = external_reference.to_s.strip.presence
      @raw_description = description.to_s.strip.presence
      @raw_lines = lines
    end

    def call
      return failure("Date paid is required", :invalid_input) unless raw_paid_on.present?

      paid_on_date = parse_date(raw_paid_on)
      return failure("Invalid paid_on date", :invalid_input) unless paid_on_date

      if raw_lines.present?
        built_lines_res = build_split_lines
        return built_lines_res if built_lines_res.failure?

        split_data = built_lines_res.value!.data
        target_entity = split_data[:entity]
        line_records = split_data[:lines]
        lines_total_cents = split_data[:total_cents]

        resolved_cents = if raw_amount_cents.present? || raw_amount.present?
          parsed = parse_cents(amount_cents: raw_amount_cents, amount: raw_amount)
          return failure("Expense amount must be greater than zero", :invalid_amount) if parsed.nil? || parsed <= 0
          if parsed != lines_total_cents
            return failure("Split lines total must equal the expense amount", :split_total_mismatch)
          end
          parsed
        else
          lines_total_cents
        end

        resolved_account = resolve_payment_account(target_entity)
        return failure("Payment account was not found", :validation_error) if resolved_account == :not_found

        expense = Expense.new(
          entity: target_entity,
          payment_account: resolved_account,
          amount_cents: resolved_cents,
          paid_on: paid_on_date,
          vendor_name: raw_vendor_name,
          external_reference: raw_external_reference,
          description: raw_description
        )
        line_records.each_with_index do |attrs, idx|
          expense.expense_lines.build(
            property: attrs[:property],
            rentable_unit: attrs[:rentable_unit],
            line_kind: attrs[:line_kind],
            amount_cents: attrs[:amount_cents],
            memo: attrs[:memo],
            position: idx
          )
        end
      else
        return failure("Property is required", :invalid_input) unless property
        return failure("Expense category is required", :invalid_input) unless expense_kind

        target_entity = entity || property.entity
        return failure("Property does not belong to entity", :ownership_mismatch) if property.entity_id != target_entity.id

        resolved_cents = parse_cents(amount_cents: raw_amount_cents, amount: raw_amount)
        return failure("Expense amount must be greater than zero", :invalid_amount) if resolved_cents.nil? || resolved_cents <= 0

        if rentable_unit.present? && rentable_unit.property_id != property.id
          return failure("Rentable unit must belong to the property", :property_mismatch)
        end

        resolved_account = resolve_payment_account(target_entity)
        return failure("Payment account was not found", :validation_error) if resolved_account == :not_found

        expense = Expense.new(
          entity: target_entity,
          property: property,
          rentable_unit: rentable_unit,
          payment_account: resolved_account,
          expense_kind: expense_kind,
          amount_cents: resolved_cents,
          paid_on: paid_on_date,
          vendor_name: raw_vendor_name,
          external_reference: raw_external_reference,
          description: raw_description
        )
      end

      unless expense.valid?
        return failure(expense.errors.full_messages.to_sentence, :validation_error, { expense: expense })
      end

      posted_expense = nil # : Expense?
      journal_entry = nil # : JournalEntry?

      Expense.transaction do
        expense.save!

        post_result = Expenses::PostService.call(expense: expense)
        if post_result.success?
          entry = post_result.value!.data[:journal_entry] # : JournalEntry
          journal_entry = entry
          expense.update_columns(posted_at: entry.posted_at)
          posted_expense = expense
        else
          raise ActiveRecord::Rollback, post_result.failure.error
        end
      end

      if (pe = posted_expense) && pe.posted?
        success({ expense: pe, journal_entry: journal_entry })
      else
        failure("Failed to post expense to ledger", :posting_failed, { expense: expense })
      end
    end

    private

      attr_reader :entity, :property, :expense_kind, :raw_paid_on, :payment_account, :payment_account_id,
                  :raw_amount_cents, :raw_amount, :rentable_unit, :raw_vendor_name, :raw_external_reference,
                  :raw_description, :raw_lines

      def build_split_lines
        raw_items = Array(raw_lines)
        return failure("At least one split line is required", :invalid_input) if raw_items.empty?

        inferred_entity = entity || property&.entity || raw_items.filter_map { |i| i[:property]&.entity }.first
        unless inferred_entity
          first_prop_id = raw_items.filter_map { |i| i[:property_id].presence }.first
          inferred_entity = Property.find_by(id: first_prop_id)&.entity if first_prop_id
        end
        return failure("Entity is required for split expense", :invalid_input) unless inferred_entity

        built = [] # : Array[Hash[Symbol, untyped]]
        total_cents = 0

        raw_items.each do |raw|
          return failure("Split line format is invalid", :invalid_input) unless raw.respond_to?(:to_h)

          item = raw.to_h.symbolize_keys
          line_prop = if item[:property].is_a?(Property)
            item[:property]
          elsif item[:property_id].present?
            inferred_entity.properties.find_by(id: item[:property_id])
          else
            property
          end

          return failure("Split line property was not found", :invalid_input) unless line_prop
          if line_prop.entity_id != inferred_entity.id
            return failure("Split line property must belong to entity", :ownership_mismatch)
          end

          line_unit = if item[:rentable_unit].is_a?(RentableUnit)
            item[:rentable_unit]
          elsif item[:rentable_unit_id].present?
            line_prop.rentable_units.find_by(id: item[:rentable_unit_id])
          end

          if (item[:rentable_unit].present? || item[:rentable_unit_id].present?) && line_unit.nil?
            return failure("Split line unit must belong to its property", :property_mismatch)
          end
          if line_unit && line_unit.property_id != line_prop.id
            return failure("Split line unit must belong to its property", :property_mismatch)
          end

          line_kind = item[:line_kind].to_s.strip.presence
          unless line_kind && Expenses::AccountMap::LINE_KINDS.include?(line_kind)
            return failure("Split line category '#{line_kind}' is invalid", :invalid_expense_kind)
          end

          line_cents = parse_cents(amount_cents: item[:amount_cents], amount: item[:amount])
          if line_cents.nil? || line_cents <= 0
            return failure("Every split line amount must be greater than zero", :invalid_amount)
          end

          total_cents += line_cents
          built << {
            property: line_prop,
            rentable_unit: line_unit,
            line_kind: line_kind,
            amount_cents: line_cents,
            memo: item[:memo].to_s.strip.presence
          }
        end

        success({ entity: inferred_entity, lines: built, total_cents: total_cents })
      end

      def resolve_payment_account(target_entity)
        if payment_account.is_a?(Account)
          payment_account
        elsif payment_account_id.present?
          account = target_entity.accounts.find_by(id: payment_account_id)
          account.nil? ? :not_found : account
        end
      end

      def parse_date(val)
        return val if val.is_a?(Date)
        Date.parse(val.to_s)
      rescue Date::Error, ArgumentError
        nil
      end

      def parse_cents(amount_cents:, amount:)
        if amount_cents.present?
          return nil unless amount_cents.is_a?(Integer)
          return nil if amount_cents <= 0

          amount_cents
        elsif amount.present?
          amt_str = amount.is_a?(Numeric) ? amount.to_s : amount.to_s.strip
          return nil unless amt_str.match?(/\A\d+(\.\d{1,2})?\z/)
          begin
            dec = BigDecimal(amt_str)
            return nil if dec <= 0

            (dec * 100).round
          rescue ArgumentError
            nil
          end
        else
          nil
        end
      end

      def success(data)
        ServiceResult.success(data)
      end

      def failure(error, code, data = {})
        ServiceResult.failure(error: error, code: code, data: data)
      end
  end
end
