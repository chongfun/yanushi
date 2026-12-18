module ChargeWaivers
  # Forgives part or all of a posted charge by posting `charge_waived`, which
  # debits the charge's income account and credits tenant_receivable. No cash
  # moves, so TaxReporting::ScheduleEEventMap leaves it off Schedule E.
  class CreateService
    AMOUNT_FORMAT = /\A\d+(\.\d{1,2})?\z/

    def self.call(charge:, amount: nil, amount_cents: nil, occurred_on: nil, memo: nil)
      new(charge: charge, amount: amount, amount_cents: amount_cents, occurred_on: occurred_on, memo: memo).call
    end

    def initialize(charge:, amount: nil, amount_cents: nil, occurred_on: nil, memo: nil)
      @charge = charge
      @raw_amount = amount
      @raw_cents = amount_cents
      @raw_occurred_on = occurred_on
      @memo = memo.is_a?(String) ? memo.strip.presence : memo.presence
    end

    def call
      unless charge.is_a?(Charge) && charge.persisted? && !charge.destroyed?
        return failure("Charge must be a persisted record", :invalid_charge)
      end

      tenancy = charge.tenancy
      return failure("Charge must belong to a tenancy", :invalid_charge) unless tenancy

      cents = resolve_cents
      return failure("Amount must be greater than zero", :invalid_input) unless cents&.positive?

      return failure("Date is required", :invalid_input) if raw_occurred_on.blank?

      occurred_on = resolve_occurred_on
      return failure("Invalid date", :invalid_input) unless occurred_on
      return failure("Date cannot be in the future", :invalid_date) if occurred_on > Date.current

      created = nil # : ChargeWaiver?
      journal_entry = nil # : JournalEntry?
      failure_result = nil # : (Dry::Monads::Result::Success | Dry::Monads::Result::Failure)?

      Charge.transaction do
        # Lock the tenancy with FOR NO KEY UPDATE before the charge so
        # concurrent balance/deposit writers serialize while remaining
        # compatible with PostgreSQL FK FOR KEY SHARE locks from postings.
        tenancy.lock!("FOR NO KEY UPDATE")
        charge.lock!

        unless charge.posted? && charge.active?
          failure_result = failure("Only an active, posted charge can be forgiven", :invalid_charge_state)
          raise ActiveRecord::Rollback
        end

        if occurred_on < charge.charge_date
          failure_result = failure("Date (#{occurred_on}) cannot precede the charge date (#{charge.charge_date})", :precedes_charge_date)
          raise ActiveRecord::Rollback
        end

        remaining_cents = charge.remaining_credit_cents
        if cents > remaining_cents
          failure_result = failure(
            "Forgiven amount (#{format_money(cents)}) exceeds what is left of this charge (#{format_money(remaining_cents)}) after deposit applications and earlier forgiveness",
            :exceeds_charge_capacity
          )
          raise ActiveRecord::Rollback
        end

        # Forgiveness only cancels debt. Checking the lowest balance from the
        # forgiveness date through today keeps a backdated forgiveness from
        # creating a historical tenant credit after an intervening payment.
        owed_cents = Accounting::TenancyBalanceQuery.min_balance_cents_between(
          tenancy: tenancy,
          from: occurred_on,
          through: Date.current
        )
        if cents > owed_cents
          failure_result = failure(
            "Forgiven amount (#{format_money(cents)}) exceeds the balance the tenant owes (#{format_money([ owed_cents, 0 ].max)})",
            :exceeds_tenancy_balance
          )
          raise ActiveRecord::Rollback
        end

        waiver = charge.waivers.create!(amount_cents: cents, occurred_on: occurred_on, memo: memo)

        post_result = post(waiver)
        unless post_result.success?
          failure_result = post_result
          raise ActiveRecord::Rollback
        end

        waiver.update_columns(posted_at: Time.current)
        created = waiver
        journal_entry = post_result.value!.data[:journal_entry]
      end

      return failure_result if failure_result

      ServiceResult.success(waiver: created, journal_entry: journal_entry)
    end

    private

      attr_reader :charge, :raw_amount, :raw_cents, :raw_occurred_on, :memo

      def post(waiver)
        tenancy = charge.tenancy
        income_account_key = Charges::PostService::INCOME_ACCOUNTS.fetch(charge.charge_kind)
        postings = [
          Accounting::PostingSpec.new(account_key: income_account_key, amount_cents: waiver.amount_cents, tenancy: tenancy),
          Accounting::PostingSpec.new(account_key: "tenant_receivable", amount_cents: -waiver.amount_cents, tenancy: tenancy)
        ]

        Accounting::PostEntryService.call(
          source: waiver,
          event_type: "charge_waived",
          occurred_on: waiver.occurred_on,
          postings: postings,
          description: memo || "Forgave #{format_money(waiver.amount_cents)} of #{charge_name}"
        )
      end

      # Matches how the charge reads in activity: its own description, else
      # the description it was posted with (e.g. "Rent - November 2026").
      def charge_name
        charge.description.presence ||
          charge.journal_entries.find_by(event_type: "charge_posted")&.description.presence ||
          charge.charge_kind.titleize
      end

      def resolve_cents
        cents = raw_cents
        return cents.is_a?(Integer) ? cents : nil unless cents.nil?

        amount = raw_amount
        return nil if amount.blank?

        str = case amount
        when BigDecimal then amount.to_s("F")
        when Numeric then amount.to_s
        else amount.to_s.strip
        end
        return nil unless str.match?(AMOUNT_FORMAT)

        (BigDecimal(str) * 100).round
      end

      def resolve_occurred_on
        value = raw_occurred_on
        return value if value.instance_of?(Date)
        return value.to_date if value.respond_to?(:to_date)

        Date.parse(value.to_s)
      rescue ArgumentError, Date::Error
        nil
      end

      def format_money(cents)
        sprintf("$%.2f", cents.to_f / 100)
      end

      def failure(error, code)
        ServiceResult.failure(error: error, code: code)
      end
  end
end
