module DepreciationEntries
  class CreateService
    def self.call(capital_asset:, tax_year:, amount: nil, amount_cents: nil, occurred_on: nil, memo: nil, entity: nil)
      new(
        capital_asset: capital_asset,
        tax_year: tax_year,
        amount: amount,
        amount_cents: amount_cents,
        occurred_on: occurred_on,
        memo: memo,
        entity: entity
      ).call
    end

    def initialize(capital_asset:, tax_year:, amount: nil, amount_cents: nil, occurred_on: nil, memo: nil, entity: nil)
      @capital_asset = capital_asset
      @tax_year = tax_year.to_i
      @raw_amount = amount
      @raw_cents = amount_cents
      @raw_occurred_on = occurred_on
      @memo = memo.to_s.strip.presence
      @entity = entity
    end

    def call
      return ServiceResult.failure(error: "Capital asset is required", code: :invalid_input) unless capital_asset.is_a?(CapitalAsset) && capital_asset.persisted?
      return ServiceResult.failure(error: "Capital asset was not found", code: :not_found) if entity && capital_asset.accounting_entity != entity
      return ServiceResult.failure(error: "Tax year is invalid", code: :invalid_input) unless (1900..2200).include?(tax_year)

      target_entity = entity || capital_asset.entity
      resolved_cents = parse_cents
      return ServiceResult.failure(error: "Depreciation amount must be greater than zero", code: :invalid_amount) if resolved_cents.nil? || resolved_cents <= 0

      occ_date = if raw_occurred_on.present?
        parse_date(raw_occurred_on)
      else
        Date.new(tax_year, 12, 31)
      end
      return ServiceResult.failure(error: "Depreciation date is invalid", code: :invalid_input) unless occ_date

      posted_record = nil # : DepreciationEntry?
      journal_entry = nil # : JournalEntry?
      failure_result = nil # : (Dry::Monads::Result::Success | Dry::Monads::Result::Failure)?

      DepreciationEntry.transaction do
        capital_asset.lock!("FOR NO KEY UPDATE")

        entry_record = DepreciationEntry.new(
          entity: target_entity,
          capital_asset: capital_asset,
          tax_year: tax_year,
          amount_cents: resolved_cents,
          occurred_on: occ_date,
          memo: memo
        )

        unless entry_record.valid?
          failure_result = ServiceResult.failure(
            error: entry_record.errors.full_messages.to_sentence,
            code: :validation_error,
            data: { depreciation_entry: entry_record }
          )
          raise ActiveRecord::Rollback
        end

        entry_record.save!

        post_res = Accounting::PostEntryService.call(
          entity: target_entity,
          source: entry_record,
          event_type: "depreciation_posted",
          occurred_on: entry_record.occurred_on,
          description: "#{tax_year} depreciation — #{capital_asset.description}",
          postings: [
            Accounting::PostingSpec.new(
              account_key: "expense_depreciation",
              amount_cents: entry_record.amount_cents,
              property: capital_asset.property,
              rentable_unit: capital_asset.rentable_unit
            ),
            Accounting::PostingSpec.new(
              account_key: "accumulated_depreciation",
              amount_cents: -entry_record.amount_cents,
              property: capital_asset.property,
              rentable_unit: capital_asset.rentable_unit
            )
          ]
        )

        unless post_res.success?
          failure_result = post_res
          raise ActiveRecord::Rollback
        end

        je = post_res.value!.data[:journal_entry] # : JournalEntry
        journal_entry = je
        entry_record.update_columns(posted_at: je.posted_at)
        posted_record = entry_record
      end

      return failure_result if failure_result

      if (pr = posted_record) && pr.posted?
        ServiceResult.success({ depreciation_entry: pr, journal_entry: journal_entry })
      else
        ServiceResult.failure(error: "Failed to post depreciation entry", code: :posting_failed)
      end
    end

    private

      attr_reader :capital_asset, :tax_year, :raw_amount, :raw_cents, :raw_occurred_on, :memo, :entity

      def parse_date(val)
        return val if val.is_a?(Date)
        Date.parse(val.to_s)
      rescue Date::Error, ArgumentError
        nil
      end

      def parse_cents
        if raw_cents.present?
          return nil unless raw_cents.is_a?(Integer) && raw_cents.positive?
          raw_cents
        elsif raw_amount.present?
          str = raw_amount.is_a?(Numeric) ? raw_amount.to_s : raw_amount.to_s.strip
          return nil unless str.match?(/\A\d+(\.\d{1,2})?\z/)
          dec = BigDecimal(str)
          return nil if dec <= 0
          (dec * 100).round
        end
      rescue ArgumentError
        nil
      end
  end
end
