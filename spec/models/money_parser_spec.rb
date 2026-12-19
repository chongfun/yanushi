require "rails_helper"

RSpec.describe MoneyParser do
  describe ".parse_cents" do
    it "parses integers, decimals, Numerics, leading $, commas, and leading dots strictly" do
      expect(described_class.parse_cents("100").cents).to eq(10_000)
      expect(described_class.parse_cents("1250.5").cents).to eq(125_050)
      expect(described_class.parse_cents("$1,250.50").cents).to eq(125_050)
      expect(described_class.parse_cents("  $2,500  ").cents).to eq(250_000)
      expect(described_class.parse_cents(".50").cents).to eq(50)
      expect(described_class.parse_cents(BigDecimal("42.75")).cents).to eq(4_275)
      expect(described_class.parse_cents(10.50).cents).to eq(1_050)
      expect(described_class.parse_cents("100.500").cents).to eq(10_050)
    end

    it "returns nil cents without error for nil or blank strings" do
      expect(described_class.parse_cents(nil)).to eq(MoneyParser::Result.new(cents: nil, error: nil))
      expect(described_class.parse_cents("   ")).to eq(MoneyParser::Result.new(cents: nil, error: nil))
    end

    it "rejects fractional cents without rounding" do
      res = described_class.parse_cents("100.005")
      expect(res).to be_invalid
      expect(res.cents).to be_nil
      expect(res.error).to eq("cannot have fractional cents")

      res_num = described_class.parse_cents(100.005)
      expect(res_num).to be_invalid
      expect(res_num.error).to eq("cannot have fractional cents")
    end

    it "rejects non-numeric, malformed comma, scientific notation, and non-finite inputs" do
      %w[abc 1e3 1,23.45 12..34 100.00.00].each do |bad|
        res = described_class.parse_cents(bad)
        expect(res).to be_invalid
        expect(res.error).to eq("is not a valid number")
      end

      expect(described_class.parse_cents(Float::INFINITY).error).to eq("is not a valid number")
      expect(described_class.parse_cents(Float::NAN).error).to eq("is not a valid number")
    end

    it "enforces allow_negative and allow_zero bounds" do
      neg = described_class.parse_cents("-5.00")
      expect(neg.error).to eq("must be greater than or equal to 0")

      neg_nonzero = described_class.parse_cents("-$5.00", allow_zero: false)
      expect(neg_nonzero.error).to eq("must be greater than 0")

      neg_ok = described_class.parse_cents("-$5.00", allow_negative: true)
      expect(neg_ok.cents).to eq(-500)

      zero_err = described_class.parse_cents("0.00", allow_zero: false)
      expect(zero_err.error).to eq("must be greater than 0")

      zero_ok = described_class.parse_cents("0.00", allow_zero: true)
      expect(zero_ok.cents).to eq(0)
    end
  end

  describe ".resolve_cents" do
    it "resolves integer amount_cents or dollar amount strings consistently" do
      expect(described_class.resolve_cents(amount_cents: 1500).cents).to eq(1500)
      expect(described_class.resolve_cents(amount_cents: "1500").error).to eq("is not a valid number")
      expect(described_class.resolve_cents(amount_cents: 0, allow_zero: false).error).to eq("must be greater than 0")
      expect(described_class.resolve_cents(amount: "12.34").cents).to eq(1234)
      expect(described_class.resolve_cents(amount: "12.345").error).to eq("cannot have fractional cents")
      expect(described_class.resolve_cents(required: true).error).to eq("is required")
      expect(described_class.resolve_cents(required: false)).to eq(MoneyParser::Result.new(cents: nil, error: nil))
    end
  end

  describe ".format_dollars" do
    it "formats cents as a two-decimal dollar string" do
      expect(described_class.format_dollars(nil)).to be_nil
      expect(described_class.format_dollars(0)).to eq("0.00")
      expect(described_class.format_dollars(125_050)).to eq("1250.50")
    end
  end

  describe "additional branch coverage cases" do
    it "handles negative allow_zero bounds, currency sign variants, and HasMoneyAttribute accessors" do
      expect(described_class.parse_cents("-$1,250.50", allow_negative: true).cents).to eq(-125_050)
      expect(described_class.parse_cents("$-50.00", allow_negative: true).cents).to eq(-5_000)
      expect(described_class.parse_cents("-5.00", allow_negative: false, allow_zero: true).error).to eq("must be greater than or equal to 0")
      expect(described_class.resolve_cents(amount_cents: -5, allow_negative: false, allow_zero: true).error).to eq("must be greater than or equal to 0")

      exp = Expense.new
      exp.raw_amount = "custom"
      expect(exp.raw_amount).to eq("custom")
      expect(exp.formatted_amount).to eq("custom")
      exp.amount = 100
      expect(exp.formatted_amount).to eq(100)
      exp.raw_amount = nil
      expect(exp.formatted_amount).to eq("100.00")
      exp.amount = "bad"
      exp.send(:money_parse_errors_map)[:other] = ""
      exp.valid?
      expect(exp.errors[:other]).to be_empty
      exp.raw_amount = nil
      exp.amount_cents = 0
      expect(exp.amount).to be_nil
      expect(exp.formatted_amount).to be_nil

      # Cover Receipts::CreateService & CorrectService edge branches cleanly
      ent = FactoryBot.create(:entity)
      other_ent = FactoryBot.create(:entity)
      prop = FactoryBot.create(:property, entity: ent)
      unit = FactoryBot.create(:rentable_unit, property: prop)
      tenancy = FactoryBot.create(:tenancy, rentable_unit: unit)
      payer = FactoryBot.create(:party, entity: ent)
      cash = ent.accounts.find_by!(key: "cash")

      res = Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: payer,
        payment_account_id: cash.id,
        amount_cents: "10000",
        received_on: Time.zone.now,
        payment_method: "check"
      )
      expect(res).to be_success

      missing_acct = Receipts::CreateService.call(
        tenancy: tenancy,
        payer_party: payer,
        payment_account_id: 999_999,
        amount: "100.00",
        received_on: Date.current,
        payment_method: "check"
      )
      expect(missing_acct).to be_failure

      r = res.value!.data[:receipt]
      other_unit = FactoryBot.create(:rentable_unit, property: FactoryBot.create(:property, entity: other_ent))
      other_tenancy = FactoryBot.create(:tenancy, rentable_unit: other_unit)
      expect(Receipts::CorrectService.call(receipt: r, tenancy: other_tenancy).failure.code).to eq(:ownership_mismatch)
      expect(Receipts::CorrectService.call(receipt: r, payer_party: FactoryBot.create(:party, entity: other_ent)).failure.code).to eq(:ownership_mismatch)
      expect(Receipts::CorrectService.call(receipt: r, payment_account_id: 999_999).failure.code).to eq(:validation_error)

      # Exercise date/account edge branches in Receipts and ClosePeriod
      expect(Receipts::CreateService.call(tenancy: tenancy, payer_party: payer, received_on: "not-a-date", payment_method: "check", amount: "100").failure.code).to eq(:invalid_input)
      expect(Accounting::ClosePeriodService.call(entity: ent, closed_through: nil, performed_by: FactoryBot.create(:user), reason: "Close").failure.code).to eq(:invalid_input)
      expect(Accounting::ClosePeriodService.call(entity: ent, closed_through: Time.zone.parse("2024-12-31 12:00:00"), performed_by: FactoryBot.create(:user), reason: "Close")).to be_success

      exp_rec = Expenses::CreateService.call(property: prop, expense_kind: "repairs", paid_on: Date.new(2025, 6, 1), amount: "120.00").value!.data[:expense]
      expect(Expenses::CorrectService.call(expense: nil).failure.code).to eq(:invalid_input)
      expect(Expenses::CorrectService.call(expense: exp_rec, amount: "120.00", paid_on: Date.new(2025, 6, 1))).to be_success
      expect(Receipts::CorrectService.call(receipt: r, amount: "bad").failure.code).to eq(:invalid_amount)

      expect(Expenses::CreateService.call(entity: ent, paid_on: Date.current, lines: []).failure.code).to eq(:invalid_input)
      expect(Expenses::CreateService.call(paid_on: Date.current, lines: [ { line_kind: "repairs", amount: "100.00" } ]).failure.code).to eq(:invalid_input)
      expect(CapitalAssets::CreateService.call(property: prop, description: "Bad", asset_class: "invalid", placed_in_service_on: Date.new(2025, 1, 1), cost: "1000.00", recovery_years_tenths: 0).failure.code).to eq(:invalid_input)
      expect(CapitalAssets::CreateService.call(property: prop, description: "Bad", asset_class: "invalid", placed_in_service_on: Date.new(2025, 1, 1), cost: "1000.00", recovery_years: "bad").failure.code).to eq(:invalid_input)
      expect(CapitalAssets::CreateService.call(property: prop, description: "Bad", asset_class: "invalid", placed_in_service_on: Date.new(2025, 1, 1), cost: "1000.00", recovery_years: 5).failure.code).to eq(:validation_error)
    end
  end
end
