module Accounting
  module OpeningBalances
    class CreateService
      def self.call(...)
        new(...).call
      end

      def initialize(
        entity:,
        account: nil,
        account_id: nil,
        direction:,
        occurred_on:,
        amount_cents: nil,
        amount: nil,
        property: nil,
        property_id: nil,
        rentable_unit: nil,
        rentable_unit_id: nil,
        tenancy: nil,
        tenancy_id: nil,
        party: nil,
        party_id: nil,
        memo: nil
      )
        @entity = entity
        @account = account
        @account_id = account_id.presence
        @direction = direction.to_s
        @occurred_on = DateParser.parse(occurred_on)
        @raw_cents = amount_cents
        @raw_amount = amount
        @property = property
        @property_id = property_id.presence
        @rentable_unit = rentable_unit
        @rentable_unit_id = rentable_unit_id.presence
        @tenancy = tenancy
        @tenancy_id = tenancy_id.presence
        @party = party
        @party_id = party_id.presence
        @memo = memo
      end

      def call
        return ServiceResult.failure(error: "Entity is required", code: :invalid_input) unless entity
        return ServiceResult.failure(error: "Cutover date is required", code: :invalid_input, field: :occurred_on) unless occurred_on

        target_account = resolve_account
        return ServiceResult.failure(error: "Account was not found for this entity", code: :not_found, field: :account_id) unless target_account
        return ServiceResult.failure(error: "Cannot target Opening Balance Equity directly", code: :invalid_account, field: :account_id) if target_account.key == "opening_balance_equity"

        cents = parse_cents
        return ServiceResult.failure(error: "Amount must be greater than $0.00", code: :invalid_input, field: :amount) if cents.nil? || cents <= 0

        resolved_tenancy = resolve_tenancy
        return ServiceResult.failure(error: "Tenancy was not found for this entity", code: :not_found, field: :tenancy_id) if @tenancy_id && !resolved_tenancy

        resolved_unit = resolve_unit || resolved_tenancy&.rentable_unit
        return ServiceResult.failure(error: "Rentable unit was not found for this entity", code: :not_found) if @rentable_unit_id && !resolved_unit

        resolved_property = resolve_property || resolved_unit&.property
        return ServiceResult.failure(error: "Property was not found for this entity", code: :not_found, field: :property_id) if @property_id && !resolved_property

        resolved_party = resolve_party
        return ServiceResult.failure(error: "Party was not found for this entity", code: :not_found, field: :party_id) if @party_id && !resolved_party

        equity_account = entity.accounts.find_by(key: "opening_balance_equity")
        return ServiceResult.failure(error: "Opening Balance Equity account not found", code: :missing_account) unless equity_account

        result = OpeningBalance.transaction do
          deposit = target_account.key == "security_deposits_held" ? resolved_tenancy&.security_deposit : nil
          if deposit
            # Same lock order and check as deposit refunds and applications: a
            # debit here reduces the held deposit and must not take it negative.
            deposit.tenancy.lock!("FOR NO KEY UPDATE")
            deposit.lock!
            timeline_res = SecurityDeposits::LiabilityTimeline.validate(
              security_deposit: deposit,
              additions: [ { occurred_on: occurred_on, delta_cents: direction == "credit" ? cents : -cents } ]
            )
            unless timeline_res.success?
              @failure_result = timeline_res
              raise ActiveRecord::Rollback
            end
          end

          record = entity.opening_balances.create!(
            account: target_account,
            direction: direction,
            amount_cents: cents,
            occurred_on: occurred_on,
            property: resolved_property,
            rentable_unit: resolved_unit,
            tenancy: resolved_tenancy,
            party: resolved_party,
            memo: memo
          )

          target_signed = direction == "debit" ? cents : -cents
          equity_signed = -target_signed

          post_res = Accounting::PostEntryService.call(
            entity: entity,
            occurred_on: occurred_on,
            event_type: "opening_balance_posted",
            source: record,
            description: memo.presence || "Opening balance — #{target_account.display_label}",
            postings: [
              Accounting::PostingSpec.new(
                account: target_account,
                amount_cents: target_signed,
                property: resolved_property,
                rentable_unit: resolved_unit,
                tenancy: resolved_tenancy,
                party: resolved_party
              ),
              Accounting::PostingSpec.new(
                account: equity_account,
                amount_cents: equity_signed,
                property: resolved_property,
                rentable_unit: resolved_unit,
                tenancy: resolved_tenancy,
                party: resolved_party
              )
            ]
          )

          unless post_res.success?
            @failure_result = ServiceResult.failure(
              data: post_res.failure.data,
              error: post_res.failure.error,
              code: post_res.failure.code,
              field: (:occurred_on if post_res.failure.code == :period_closed)
            )
            raise ActiveRecord::Rollback
          end

          record.update!(posted_at: Time.zone.now)
          ServiceResult.success(opening_balance: record, journal_entry: post_res.value!.data[:journal_entry]) #$ data
        end

        @failure_result || result
      rescue ActiveRecord::RecordInvalid => e
        ServiceResult.failure(error: e.record.errors.full_messages.to_sentence, code: :validation_error)
      end

      private

        attr_reader :entity, :direction, :occurred_on, :memo

        def resolve_account
          given = @account
          return given if given.is_a?(Account) && given.entity_id == entity.id
          return nil if @account_id.blank?

          entity.accounts.active.find_by(id: @account_id)
        end

        def resolve_tenancy
          given = @tenancy
          return given if given.is_a?(Tenancy) && given.accounting_entity&.id == entity.id
          return nil if @tenancy_id.blank?

          entity.tenancies.find_by(id: @tenancy_id)
        end

        def resolve_unit
          given = @rentable_unit
          return given if given.is_a?(RentableUnit) && given.property&.entity_id == entity.id
          return nil if @rentable_unit_id.blank?

          entity.rentable_units.find_by(id: @rentable_unit_id)
        end

        def resolve_property
          given = @property
          return given if given.is_a?(Property) && given.entity_id == entity.id
          return nil if @property_id.blank?

          entity.properties.find_by(id: @property_id)
        end

        def resolve_party
          given = @party
          return given if given.is_a?(Party) && given.entity_id == entity.id
          return nil if @party_id.blank?

          entity.parties.find_by(id: @party_id)
        end

        def parse_cents
          MoneyParser.resolve_cents(amount_cents: @raw_cents, amount: @raw_amount, allow_zero: false).cents
        end
    end
  end
end
