module Accounting
  module OpeningBalances
    class VoidService
      def self.call(entity:, opening_balance:, occurred_on: nil)
        new(entity: entity, opening_balance: opening_balance, occurred_on: occurred_on).call
      end

      def initialize(entity:, opening_balance:, occurred_on: nil)
        @entity = entity
        @opening_balance = opening_balance
        @occurred_on = occurred_on
      end

      def call
        unless entity && opening_balance && opening_balance.entity_id == entity.id
          return ServiceResult.failure(error: "Opening balance was not found.", code: :not_found)
        end

        if opening_balance.voided?
          return ServiceResult.failure(error: "Opening balance has already been voided.", code: :already_voided)
        end

        reversal_entry = nil # : JournalEntry?

        OpeningBalance.transaction do
          deposit = held_deposit
          if deposit
            # Same lock order as security-deposit refunds and applications:
            # Tenancy -> SecurityDeposit, then the opening balance.
            deposit.tenancy.lock!("FOR NO KEY UPDATE")
            deposit.lock!
          end

          opening_balance.lock!
          if opening_balance.voided?
            @failure_result = ServiceResult.failure(error: "Opening balance has already been voided.", code: :already_voided)
            raise ActiveRecord::Rollback
          end

          if deposit
            # Refunds or applications may already rely on this imported deposit.
            timeline_res = SecurityDeposits::LiabilityTimeline.validate(
              security_deposit: deposit,
              removing_opening_balance_ids: [ opening_balance.id ]
            )
            unless timeline_res.success?
              @failure_result = timeline_res
              raise ActiveRecord::Rollback
            end
          end

          orig_entry = opening_balance.journal_entries.find_by(event_type: "opening_balance_posted")
          if orig_entry
            rev_res = Accounting::ReverseEntryService.call(
              journal_entry: orig_entry,
              occurred_on: occurred_on || orig_entry.occurred_on
            )
            unless rev_res.success?
              @failure_result = rev_res
              raise ActiveRecord::Rollback
            end
            reversal_entry = rev_res.value!.data[:journal_entry]
          end

          opening_balance.update!(voided_at: Time.zone.now)
        end

        failure_result = @failure_result
        return failure_result if failure_result

        ServiceResult.success(opening_balance: opening_balance, reversal_entry: reversal_entry)
      end

      private

        attr_reader :entity, :opening_balance, :occurred_on

        # The tenancy's security deposit, when this opening balance carried a
        # deposit into the deposit liability account.
        def held_deposit
          ob = opening_balance
          return nil unless ob && ob.account&.key == "security_deposits_held"

          ob.tenancy&.security_deposit
        end
    end
  end
end
