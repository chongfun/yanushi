module Expenses
  class CorrectService
    def self.call(
      expense:,
      property: nil,
      rentable_unit: :not_set,
      payment_account: :not_set,
      payment_account_id: :not_set,
      expense_kind: nil,
      amount_cents: nil,
      amount: nil,
      paid_on: nil,
      vendor_name: :not_set,
      external_reference: :not_set,
      description: :not_set,
      entity: nil,
      lines: :not_set
    )
      new(
        expense: expense,
        property: property,
        rentable_unit: rentable_unit,
        payment_account: payment_account,
        payment_account_id: payment_account_id,
        expense_kind: expense_kind,
        amount_cents: amount_cents,
        amount: amount,
        paid_on: paid_on,
        vendor_name: vendor_name,
        external_reference: external_reference,
        description: description,
        entity: entity,
        lines: lines
      ).call
    end

    def initialize(
      expense:,
      property: nil,
      rentable_unit: :not_set,
      payment_account: :not_set,
      payment_account_id: :not_set,
      expense_kind: nil,
      amount_cents: nil,
      amount: nil,
      paid_on: nil,
      vendor_name: :not_set,
      external_reference: :not_set,
      description: :not_set,
      entity: nil,
      lines: :not_set
    )
      @expense = expense
      @raw_property_arg = property
      @raw_expense_kind_arg = expense_kind
      @target_property = property || expense&.property
      @raw_rentable_unit = rentable_unit
      @raw_payment_account = payment_account
      @raw_payment_account_id = payment_account_id
      @target_expense_kind = expense_kind.presence || expense&.expense_kind
      @raw_amount_cents = amount_cents
      @raw_amount = amount
      @raw_paid_on = paid_on || expense&.paid_on
      @raw_vendor_name = vendor_name
      @raw_external_reference = external_reference
      @raw_description = description
      @entity = entity
      @raw_lines = lines
    end

    def call
      return failure("Expense is required", :invalid_input) unless expense

      owner_entity = entity || expense.accounting_entity
      if entity && expense.accounting_entity != entity
        return failure("Expense was not found", :not_found)
      end

      return failure("Expense entity is required", :invalid_input) unless owner_entity

      split_lines_payload = resolve_lines_payload(owner_entity)
      return split_lines_payload if split_lines_payload.is_a?(Dry::Monads::Result::Failure)

      resolved_split_lines = split_lines_payload

      if resolved_split_lines.nil?
        target_prop = target_property
        unless target_prop
          return failure("Property is required", :invalid_input)
        end

        target_kind = target_expense_kind
        unless target_kind
          return failure("Expense category is required", :invalid_input)
        end

        target_owner = target_prop.accounting_entity
        if target_owner.nil? || target_owner != owner_entity
          return failure("Cannot transfer expense to another entity's property", :ownership_mismatch)
        end

        resolved_unit = if raw_rentable_unit == :not_set
          expense.rentable_unit
        else
          raw_rentable_unit
        end

        if resolved_unit.present? && resolved_unit.property_id != target_prop.id
          return failure("Rentable unit must belong to the selected property", :property_mismatch)
        end
      else
        target_prop = nil
        target_kind = nil
        resolved_unit = nil
      end

      target_account = if raw_payment_account == :not_set && raw_payment_account_id == :not_set
        expense.payment_account
      elsif raw_payment_account.is_a?(Account)
        raw_payment_account
      elsif raw_payment_account_id != :not_set && raw_payment_account_id.present?
        owner_entity.accounts.find_by(id: raw_payment_account_id)
      else
        expense.payment_account
      end

      return failure("Payment account was not found", :validation_error) if target_account.nil?

      if target_account.entity_id != owner_entity.id
        return failure("Cannot assign payment account belonging to another entity", :ownership_mismatch)
      end

      paid_on_date = parse_date(raw_paid_on)
      return failure("Invalid paid_on date", :invalid_input) unless paid_on_date

      resolved_cents = if resolved_split_lines && raw_amount_cents.nil? && raw_amount.nil?
        resolved_split_lines.sum { |l| l[:amount_cents] }
      else
        parse_cents
      end

      if resolved_cents.nil? || resolved_cents <= 0
        return failure("Expense amount must be greater than zero", :invalid_amount)
      end

      if resolved_split_lines && resolved_cents != resolved_split_lines.sum { |l| l[:amount_cents] }
        return failure("Split lines total must equal the expense amount", :split_total_mismatch)
      end

      vendor = raw_vendor_name == :not_set ? expense.vendor_name : raw_vendor_name.to_s.strip.presence
      ref = raw_external_reference == :not_set ? expense.external_reference : raw_external_reference.to_s.strip.presence
      desc = raw_description == :not_set ? expense.description : raw_description.to_s.strip.presence

      creation_failure = nil # : Dry::Monads::Result::Failure?

      result = expense.with_lock do
        if expense.superseded?
          replacement = expense.superseded_by
          if matches_replacement?(replacement, target_prop, target_kind, resolved_cents, paid_on_date, resolved_unit, target_account, vendor, ref, desc, resolved_split_lines)
            return success({ original: expense, replacement: replacement, expense: replacement })
          else
            return failure("Expense has already been corrected with different attributes", :idempotency_conflict)
          end
        end

        if expense.voided?
          return failure("Expense has already been voided", :already_voided)
        end

        active_reimbursements = expense.reimbursement_charges.active.includes(tenancy: :rentable_unit).order(:id).to_a
        active_reimbursements.each(&:lock!)
        active_reimbursements.select!(&:active?)

        total_reimbursements_cents = active_reimbursements.sum(&:amount_cents)
        if resolved_cents < total_reimbursements_cents
          return failure(
            "Corrected expense amount (#{format_money(resolved_cents)}) is less than total active reimbursements (#{format_money(total_reimbursements_cents)})",
            :exceeds_expense_amount
          )
        end

        reimb_check = validate_reimbursements_for_correction(
          active_reimbursements: active_reimbursements,
          target_prop: target_prop,
          resolved_unit: resolved_unit,
          resolved_split_lines: resolved_split_lines
        )
        return reimb_check if reimb_check

        entry = expense.journal_entries.find_by(event_type: "expense_posted")
        if entry
          reversal_res = Accounting::ReverseEntryService.call(
            journal_entry: entry,
            occurred_on: expense.paid_on
          )
          return reversal_res unless reversal_res.success?
        end

        create_res = Expenses::CreateService.call(
          entity: owner_entity,
          property: target_prop,
          rentable_unit: resolved_unit,
          payment_account: target_account,
          expense_kind: target_kind,
          amount_cents: resolved_cents,
          paid_on: paid_on_date,
          vendor_name: vendor,
          external_reference: ref,
          description: desc,
          lines: resolved_split_lines
        )

        unless create_res.success?
          creation_failure = create_res
          raise ActiveRecord::Rollback
        end

        replacement = create_res.value!.data[:expense]

        active_reimbursements.each do |reimb|
          reimb_entry = reimb.journal_entries.find_by(event_type: "charge_posted")
          if reimb_entry
            reimb_rev_res = Accounting::ReverseEntryService.call(
              journal_entry: reimb_entry,
              occurred_on: reimb.charge_date,
              description: "Restated with corrected source expense ##{expense.id}"
            )
            unless reimb_rev_res.success?
              creation_failure = reimb_rev_res
              raise ActiveRecord::Rollback
            end
          end

          new_reimb_res = Charges::CreateService.call(
            tenancy: reimb.tenancy,
            charge_kind: "reimbursement",
            amount_cents: reimb.amount_cents,
            charge_date: reimb.charge_date,
            due_on: reimb.due_on,
            description: reimb.description,
            source_expense: replacement
          )
          unless new_reimb_res.success?
            creation_failure = new_reimb_res
            raise ActiveRecord::Rollback
          end

          new_reimb = new_reimb_res.value!.data[:charge]
          reimb.update_columns(
            voided_at: Time.current,
            superseded_by_id: new_reimb.id
          )
        end

        expense.update_columns(
          voided_at: Time.current,
          superseded_by_id: replacement.id
        )

        success({
          original: expense,
          replacement: replacement,
          expense: replacement,
          journal_entry: create_res.value!.data[:journal_entry]
        })
      end

      return creation_failure if creation_failure

      result
    end

    private

      attr_reader :expense, :raw_property_arg, :raw_expense_kind_arg, :target_property, :raw_rentable_unit,
                  :raw_payment_account, :raw_payment_account_id, :target_expense_kind, :raw_amount_cents,
                  :raw_amount, :raw_paid_on, :raw_vendor_name, :raw_external_reference, :raw_description,
                  :entity, :raw_lines

      def resolve_lines_payload(owner_entity)
        if raw_lines != :not_set
          return nil if raw_lines.nil?

          return normalize_lines(Array(raw_lines), owner_entity)
        end

        if expense.split? && raw_property_arg.nil? && raw_expense_kind_arg.nil?
          expense.expense_lines.map do |l|
            {
              property: l.property,
              rentable_unit: l.rentable_unit,
              line_kind: l.line_kind,
              amount_cents: l.amount_cents,
              memo: l.memo
            }
          end
        else
          nil
        end
      end

      def normalize_lines(raw_items, owner_entity)
        return failure("At least one split line is required", :invalid_input) if raw_items.empty?

        normalized = [] # : Array[Hash[Symbol, untyped]]
        raw_items.each do |raw|
          return failure("Split line format is invalid", :invalid_input) unless raw.respond_to?(:to_h)

          item = raw.to_h.symbolize_keys
          prop = item[:property].is_a?(Property) ? item[:property] : owner_entity.properties.find_by(id: item[:property_id])
          return failure("Split line property was not found", :invalid_input) unless prop
          return failure("Split line property must belong to entity", :ownership_mismatch) if prop.entity_id != owner_entity.id

          unit = if item[:rentable_unit].is_a?(RentableUnit)
            item[:rentable_unit]
          elsif item[:rentable_unit_id].present?
            prop.rentable_units.find_by(id: item[:rentable_unit_id])
          end
          if (item[:rentable_unit].present? || item[:rentable_unit_id].present?) && unit.nil?
            return failure("Split line unit must belong to its property", :property_mismatch)
          end
          if unit && unit.property_id != prop.id
            return failure("Split line unit must belong to its property", :property_mismatch)
          end

          line_kind = item[:line_kind].to_s.strip.presence
          unless line_kind && Expenses::AccountMap::LINE_KINDS.include?(line_kind)
            return failure("Split line category '#{line_kind}' is invalid", :invalid_expense_kind)
          end

          cents = parse_line_cents(item[:amount_cents], item[:amount])
          if cents.nil? || cents <= 0
            return failure("Every split line amount must be greater than zero", :invalid_amount)
          end

          normalized << {
            property: prop,
            rentable_unit: unit,
            line_kind: line_kind,
            amount_cents: cents,
            memo: item[:memo].to_s.strip.presence
          }
        end
        normalized
      end

      def validate_reimbursements_for_correction(active_reimbursements:, target_prop:, resolved_unit:, resolved_split_lines:)
        if resolved_split_lines
          active_reimbursements.each do |reimb|
            if reimb.security_deposit_applications.active.exists?
              return failure(
                "Active reimbursement charge ##{reimb.id} has active security deposit applications. Void or correct the deposit applications first.",
                :active_deposit_applications
              )
            end

            if reimb.waivers.active.exists?
              return failure(
                "Active reimbursement charge ##{reimb.id} has active forgiveness. Void the forgiveness first.",
                :active_waivers
              )
            end
          end

          active_reimbursements.group_by { |r| r.tenancy&.property&.id }.each do |prop_id, prop_reimbs|
            matching_lines = resolved_split_lines.select do |l|
              l[:property].id == prop_id && Expense::EXPENSE_KINDS.include?(l[:line_kind])
            end
            if matching_lines.empty?
              return failure(
                "Active reimbursement charge ##{prop_reimbs.first.id} belongs to a property removed from the corrected expense",
                :property_mismatch
              )
            end

            prop_reimbs.each do |reimb|
              reimb_unit_id = reimb.tenancy&.rentable_unit_id
              eligible_cents = matching_lines.select do |l|
                l[:rentable_unit].nil? || l[:rentable_unit].id == reimb_unit_id
              end.sum { |l| l[:amount_cents] }

              if eligible_cents.zero?
                return failure(
                  "Active reimbursement charge ##{reimb.id} belongs to a unit excluded from the corrected expense",
                  :unit_mismatch
                )
              end
            end

            shared_cap = 0
            unit_caps = Hash.new(0) # : Hash[Integer, Integer]
            matching_lines.each do |l|
              line_cents = l[:amount_cents].to_i
              if (line_unit = l[:rentable_unit])
                unit_caps[line_unit.id] = (unit_caps.fetch(line_unit.id, 0) + line_cents).to_i
              else
                shared_cap += line_cents
              end
            end

            reimbs_by_unit = prop_reimbs.group_by { |r| r.tenancy&.rentable_unit_id }.transform_values { |rs| rs.sum(&:amount_cents) }
            reimbs_by_unit.each do |reimb_unit_id, unit_reimb_cents|
              eligible_cap = (reimb_unit_id ? (unit_caps[reimb_unit_id] || 0) : 0) + shared_cap
              if unit_reimb_cents > eligible_cap
                return failure(
                  "Corrected allocation (#{format_money(eligible_cap)}) is less than active reimbursements (#{format_money(unit_reimb_cents)})",
                  :exceeds_expense_amount
                )
              end
            end

            shared_overflow = reimbs_by_unit.sum do |reimb_unit_id, unit_reimb_cents|
              own_cap = reimb_unit_id ? (unit_caps[reimb_unit_id] || 0) : 0
              [ unit_reimb_cents - own_cap, 0 ].max
            end
            if shared_overflow > shared_cap
              total_for_prop = prop_reimbs.sum(&:amount_cents)
              deductible_cap = matching_lines.sum { |l| l[:amount_cents] }
              return failure(
                "Corrected allocation (#{format_money(deductible_cap)}) is less than active reimbursements (#{format_money(total_for_prop)})",
                :exceeds_expense_amount
              )
            end
          end
          return nil
        end

        active_reimbursements.each do |reimb|
          if reimb.security_deposit_applications.active.exists?
            return failure(
              "Active reimbursement charge ##{reimb.id} has active security deposit applications. Void or correct the deposit applications first.",
              :active_deposit_applications
            )
          end

          if reimb.waivers.active.exists?
            return failure(
              "Active reimbursement charge ##{reimb.id} has active forgiveness. Void the forgiveness first.",
              :active_waivers
            )
          end

          reimb_tenancy = reimb.tenancy
          if target_prop && reimb_tenancy&.property&.id != target_prop.id
            return failure(
              "Active reimbursement charge ##{reimb.id} belongs to a tenancy on the original property and cannot be transferred to a different property",
              :property_mismatch
            )
          end

          if resolved_unit.present? && reimb_tenancy&.rentable_unit_id != resolved_unit.id
            return failure(
              "Active reimbursement charge ##{reimb.id} belongs to a tenancy on a different unit than the corrected unit-scoped expense",
              :unit_mismatch
            )
          end
        end

        nil
      end

      def parse_line_cents(raw_c, raw_a)
        if raw_c.present?
          return nil unless raw_c.is_a?(Integer) && raw_c.positive?

          raw_c
        elsif raw_a.present?
          amt_str = raw_a.is_a?(Numeric) ? raw_a.to_s : raw_a.to_s.strip
          return nil unless amt_str.match?(/\A\d+(\.\d{1,2})?\z/)
          dec = BigDecimal(amt_str)
          return nil if dec <= 0

          (dec * 100).round
        end
      rescue ArgumentError
        nil
      end

      def parse_date(val)
        return val if val.is_a?(Date)
        Date.parse(val.to_s)
      rescue Date::Error, ArgumentError
        nil
      end

      def parse_cents
        if raw_amount_cents.present?
          return nil unless raw_amount_cents.is_a?(Integer)
          return nil if raw_amount_cents <= 0

          raw_amount_cents
        elsif raw_amount.present?
          amt_str = raw_amount.is_a?(Numeric) ? raw_amount.to_s : raw_amount.to_s.strip
          return nil unless amt_str.match?(/\A\d+(\.\d{1,2})?\z/)
          begin
            dec = BigDecimal(amt_str)
            return nil if dec <= 0

            (dec * 100).round
          rescue ArgumentError
            nil
          end
        elsif expense
          expense.amount_cents
        else
          nil
        end
      end

      def matches_replacement?(replacement, target_prop, target_kind, cents, date, unit, account, vendor, ref, desc, split_lines)
        return false unless replacement
        return false unless replacement.payment_account_id == account.id &&
                            replacement.amount_cents == cents &&
                            replacement.paid_on == date &&
                            replacement.vendor_name == vendor &&
                            replacement.external_reference == ref &&
                            replacement.description == desc

        if split_lines
          rep_sigs = replacement.expense_lines.map { |l| [ l.property_id, l.rentable_unit_id, l.line_kind, l.amount_cents, l.memo ] }
          new_sigs = split_lines.map { |l| [ l[:property].id, l[:rentable_unit]&.id, l[:line_kind], l[:amount_cents], l[:memo] ] }
          rep_sigs == new_sigs
        else
          replacement.property_id == target_prop&.id &&
            replacement.rentable_unit_id == unit&.id &&
            replacement.expense_kind == target_kind.to_s
        end
      end

      def format_money(cents)
        sprintf("$%.2f", cents / 100.0)
      end

      def success(data)
        ServiceResult.success(data)
      end

      def failure(error, code)
        ServiceResult.failure(error: error, code: code)
      end
  end
end
