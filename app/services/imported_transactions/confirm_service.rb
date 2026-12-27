module ImportedTransactions
  class ConfirmService
    def self.call(...)
      new(...).call
    end

    def initialize(entity:, transaction:, params: {}, create_alias: false, requested_alias: nil, create_vendor_rule: false, vendor_rule_pattern: nil)
      @entity = entity
      @transaction = transaction
      @params = params || {}
      @create_aliases = create_alias
      @requested_alias = requested_alias.presence
      @create_vendor_rule = create_vendor_rule
      @vendor_rule_pattern = vendor_rule_pattern.presence
    end

    def call
      return failure("Imported transaction was not found.", :not_found) unless transaction.entity_id == entity.id

      confirmed_source = nil # : ImportedTransaction::source_record?
      failure_result = nil # : ServiceResult::failed?

      transaction.transaction do
        begin
          # Deleting a document deletes its transactions, so either lock
          # failing means this transaction is gone.
          transaction.source_document&.lock!
          transaction.lock!
          transaction.reload
        rescue ActiveRecord::RecordNotFound
          failure_result = failure("Imported transaction was not found.", :gone)
          raise ActiveRecord::Rollback
        end

        if transaction.confirmed?
          if transaction.confirmed_source.present?
            confirmed_source = transaction.confirmed_source
            next
          else
            failure_result = failure("Already confirmed but confirmed source record is missing", :confirmation_error)
            raise ActiveRecord::Rollback
          end
        end

        submitted_lock_version = params[:lock_version] || params["lock_version"] # : (Integer | String)?
        if submitted_lock_version.present? && transaction.lock_version.to_s != submitted_lock_version.to_s
          failure_result = failure("This transaction was updated in another session. Please reload to review the latest changes.", :conflict)
          raise ActiveRecord::Rollback
        end

        if params.present?
          transaction.assign_attributes(params)
          apply_matched_status
        end

        if transaction.ignored?
          transaction.status = "ignored"
          transaction.dismissed_at = Time.zone.now
          transaction.confirmed_source = nil
          transaction.save!
          entity.increment_inbox_revision!
          next
        end

        unless transaction.valid?
          failure_result = failure(transaction.errors.full_messages.to_sentence, :validation_error)
          raise ActiveRecord::Rollback
        end

        if transaction.unknown?
          transaction.errors.add(:transaction_kind, "Choose how to record this transaction")
          failure_result = failure("Transaction requires classification before confirmation", :classification_required)
          raise ActiveRecord::Rollback
        end

        unless transaction.confirmable?
          attach_confirmability_errors
          failure_result = failure("Cannot confirm: missing required fields or invalid state", :not_confirmable)
          raise ActiveRecord::Rollback
        end

        dispatch_result = case transaction.transaction_kind
        when "tenant_receipt"
          confirm_receipt
        when "security_deposit", "security_deposit_received"
          confirm_security_deposit_receive
        when "security_deposit_refunded"
          confirm_security_deposit_refund
        when "expense"
          confirm_expense
        when "transfer"
          confirm_transfer
        else
          failure("Transaction requires classification before confirmation", :classification_required)
        end

        unless dispatch_result.success?
          failure_result = dispatch_result
          raise ActiveRecord::Rollback
        end

        created_source = dispatch_result.value!.data[:source]
        create_party_aliases if create_aliases?
        save_vendor_rule if create_vendor_rule? && transaction.expense?

        transaction.status = "confirmed"
        transaction.confirmed_source = created_source
        transaction.save!
        entity.increment_inbox_revision!
        confirmed_source = created_source
      end

      return failure_result if failure_result

      EntityInboxChannel.broadcast_remove_to(
        entity,
        target: "imported_transaction_#{transaction.id}"
      )
      ImportedTransactions::InboxBroadcastService.call(entity: entity)

      success(confirmed_source)
    rescue ActiveRecord::StaleObjectError
      failure("This transaction was updated in another session. Please reload to review the latest changes.", :conflict)
    rescue ActiveRecord::RecordNotUnique
      failure("This transaction has already been recorded in another confirmed source.", :duplicate)
    rescue ActiveRecord::RecordNotFound => e
      failure(e.message.presence || "Required record was not found.", :not_found)
    rescue ActiveRecord::RecordInvalid => e
      failure(e.record.errors.full_messages.to_sentence, :validation_error)
    end

    private

      attr_reader :entity, :transaction, :params, :requested_alias, :vendor_rule_pattern

      def apply_matched_status
        if transaction.matched_party_id.present? && transaction.matched_tenancy_id.present?
          transaction.status = "matched"
        elsif transaction.expense? && transaction.matched_property_id.present? && transaction.suggested_expense_kind.present?
          transaction.status = "matched"
        elsif transaction.transfer? && transaction.effective_payment_account_id.present? && transaction.counterparty_account_id.present?
          transaction.status = "matched"
        elsif transaction.security_deposit_refunded? && transaction.matched_tenancy_id.present?
          transaction.status = "matched"
        end
      end

      def attach_confirmability_errors
        if transaction.tenant_receipt?
          transaction.errors.add(:matched_party_id, "Select a payer") if transaction.matched_party_id.blank?
          transaction.errors.add(:matched_tenancy_id, "Select a tenancy") if transaction.matched_tenancy_id.blank?
          transaction.errors.add(:payment_method, "Select a payment method") if transaction.payment_method.blank?
        elsif transaction.security_deposit_inflow?
          transaction.errors.add(:matched_party_id, "Select a payer") if transaction.matched_party_id.blank?
          if transaction.matched_tenancy_id.blank?
            transaction.errors.add(:matched_tenancy_id, "Select a tenancy")
          elsif (tenancy = entity.tenancies.find_by(id: transaction.matched_tenancy_id)) && tenancy.security_deposit.blank?
            transaction.errors.add(:matched_tenancy_id, "Set up a security deposit for this tenancy first")
          end
        elsif transaction.security_deposit_refunded?
          if transaction.matched_tenancy_id.blank?
            transaction.errors.add(:matched_tenancy_id, "Select a tenancy")
          elsif (tenancy = entity.tenancies.find_by(id: transaction.matched_tenancy_id)) && tenancy.security_deposit.blank?
            transaction.errors.add(:matched_tenancy_id, "Set up a security deposit for this tenancy first")
          end
        elsif transaction.expense?
          transaction.errors.add(:matched_property_id, "Select a property") if transaction.matched_property_id.blank?
          unless Expense::EXPENSE_KINDS.include?(transaction.suggested_expense_kind.to_s)
            transaction.errors.add(:suggested_expense_kind, "Select an expense category")
          end
        elsif transaction.transfer?
          from_id = transaction.effective_payment_account_id
          to_id = transaction.counterparty_account_id
          transaction.errors.add(:payment_account_id, "Select a statement account") if from_id.blank?
          if to_id.blank?
            transaction.errors.add(:counterparty_account_id, "Select a transfer account")
          elsif from_id.present? && from_id == to_id
            transaction.errors.add(:counterparty_account_id, "Transfer account must differ from the statement account")
          end
        end
      end

      def confirm_receipt
        tenancy = entity.tenancies.find_by(id: transaction.matched_tenancy_id)
        payer_party = entity.parties.find_by(id: transaction.matched_party_id)

        result = Receipts::CreateService.call(
          tenancy: tenancy,
          payer_party: payer_party,
          payment_account_id: transaction.effective_payment_account_id,
          amount_cents: transaction.amount_cents,
          received_on: transaction.occurred_on,
          payment_method: transaction.payment_method,
          external_reference: transaction.external_reference
        )

        if result.success?
          ServiceResult.success(source: result.value!.data[:receipt]) #$ recorded
        else
          result
        end
      end

      def confirm_security_deposit_receive
        tenancy = entity.tenancies.find_by(id: transaction.matched_tenancy_id)
        deposit = tenancy&.security_deposit
        unless deposit
          return failure(
            "No security-deposit requirement exists for this tenancy. Set up the security deposit before confirming this import.",
            :missing_security_deposit
          )
        end

        payer_party = entity.parties.find_by(id: transaction.matched_party_id)
        result = SecurityDepositTransactions::ReceiveService.call(
          security_deposit: deposit,
          party: payer_party,
          payment_account_id: transaction.explicit_payment_account_id,
          amount_cents: transaction.amount_cents,
          occurred_on: transaction.occurred_on,
          external_reference: transaction.external_reference
        )

        if result.success?
          ServiceResult.success(source: result.value!.data[:transaction]) #$ recorded
        else
          result
        end
      end

      def confirm_security_deposit_refund
        tenancy = entity.tenancies.find_by(id: transaction.matched_tenancy_id)
        deposit = tenancy&.security_deposit
        unless deposit
          return failure(
            "No security-deposit requirement exists for this tenancy. Set up the security deposit before confirming this refund.",
            :missing_security_deposit
          )
        end

        party = entity.parties.find_by(id: transaction.matched_party_id)
        result = SecurityDepositTransactions::RefundService.call(
          security_deposit: deposit,
          party: party,
          payment_account_id: transaction.explicit_payment_account_id,
          amount_cents: transaction.amount_cents,
          occurred_on: transaction.occurred_on,
          external_reference: transaction.external_reference,
          memo: transaction.description
        )

        if result.success?
          ServiceResult.success(source: result.value!.data[:transaction]) #$ recorded
        else
          result
        end
      end

      def confirm_expense
        property = entity.properties.find_by(id: transaction.matched_property_id)
        rentable_unit = nil
        if transaction.matched_rentable_unit_id.present?
          rentable_unit = property&.rentable_units&.find_by(id: transaction.matched_rentable_unit_id)
          unless rentable_unit
            transaction.errors.add(:matched_rentable_unit_id, "must belong to the selected property")
            return failure("The selected unit does not belong to the selected property.", :validation_error)
          end
        end

        result = Expenses::CreateService.call(
          entity: entity,
          property: property,
          rentable_unit: rentable_unit,
          expense_kind: transaction.suggested_expense_kind,
          paid_on: transaction.occurred_on,
          payment_account_id: transaction.effective_payment_account_id,
          amount_cents: transaction.amount_cents,
          vendor_name: transaction.vendor_name.presence || transaction.payer_name,
          external_reference: transaction.external_reference,
          description: transaction.description.presence || transaction.raw_text
        )

        if result.success?
          ServiceResult.success(source: result.value!.data[:expense]) #$ recorded
        else
          result
        end
      end

      def confirm_transfer
        account_id = transaction.effective_payment_account_id
        counterparty_id = transaction.counterparty_account_id

        from_id, to_id = if transaction.inflow?
          [ counterparty_id, account_id ]
        else
          [ account_id, counterparty_id ]
        end

        result = Transfers::CreateService.call(
          entity: entity,
          from_account_id: from_id,
          to_account_id: to_id,
          occurred_on: transaction.occurred_on,
          amount_cents: transaction.amount_cents,
          memo: transaction.description.presence || transaction.raw_text,
          external_reference: transaction.external_reference
        )

        if result.success?
          ServiceResult.success(source: result.value!.data[:transfer]) #$ recorded
        else
          result
        end
      end

      def create_party_aliases
        party = transaction.matched_party
        return unless party

        proposed = transaction.proposed_alias_for(party)
        return unless proposed

        if requested_alias.present? && requested_alias != proposed
          return
        end

        create_party_alias(proposed)
      end

      def create_aliases?
        @create_aliases
      end

      def create_vendor_rule?
        @create_vendor_rule
      end

      def save_vendor_rule
        pattern = (vendor_rule_pattern || transaction.vendor_name || transaction.description).to_s.strip.downcase.squish
        kind = transaction.suggested_expense_kind
        return if pattern.blank? || kind.blank?

        rule = entity.vendor_rules.find_or_initialize_by(match_pattern: pattern)
        rule.vendor_name = transaction.vendor_name if transaction.vendor_name.present?
        rule.property_id = transaction.matched_property_id
        rule.rentable_unit_id = transaction.matched_rentable_unit_id
        rule.expense_kind = kind
        rule.save!
      end

      def create_party_alias(alias_name)
        party = transaction.matched_party
        return unless party&.alias_candidate?(alias_name)

        party.party_aliases.create!(alias_name: alias_name)
      end

      def success(data)
        ServiceResult.success(source: data, confirmed_source: data, transaction: transaction) #$ data
      end

      def failure(error, code)
        ServiceResult.failure(error: error, code: code)
      end
  end
end
