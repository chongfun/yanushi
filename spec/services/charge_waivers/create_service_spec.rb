require "rails_helper"

RSpec.describe ChargeWaivers::CreateService do
  let(:user) { create(:entity) }
  let(:property) { create(:property, entity: user) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) do
    create(:tenancy, rentable_unit: unit, agreement_type: "month_to_month", commencement_date: Date.new(2025, 1, 1), termination_date: nil)
  end
  let!(:rent_term) do
    create(:rent_term, tenancy: tenancy, amount_cents: 200_000, effective_from: Date.new(2025, 1, 1), effective_until: nil)
  end
  let(:party) { create(:party, entity: user) }

  let(:rent_charge) do
    Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "rent",
      amount_cents: 200_000,
      charge_date: Date.new(2026, 11, 1),
      description: "November 2026 Rent"
    ).value!.data[:charge]
  end

  before do
    Accounting::ChartOfAccounts.ensure_for(user)
    create(:tenancy_party, tenancy: tenancy, party: party)
  end

  def pay(cents, on)
    Receipts::CreateService.call(
      tenancy: tenancy,
      payer_party: party,
      amount_cents: cents,
      received_on: on,
      payment_method: "zelle"
    ).value!
  end

  def account_balance(key)
    Accounting::AccountBalanceQuery.call(account: user.accounts.find_by!(key: key))
  end

  context "when a tenant comes up a few cents short across split payments" do
    before do
      rent_charge
      pay(100_000, Date.new(2026, 11, 3))
      pay(99_963, Date.new(2026, 11, 5))
    end

    it "forgives the shortfall, clearing the balance and netting rental income" do
      expect(tenancy.balance_cents).to eq(37)

      result = described_class.call(
        charge: rent_charge,
        amount: "0.37",
        occurred_on: Date.new(2026, 11, 30),
        memo: "Shortfall across split payments"
      )

      expect(result).to be_success
      waiver = result.value!.data[:waiver]
      expect(waiver).to be_persisted
      expect(waiver.amount_cents).to eq(37)
      expect(waiver.occurred_on).to eq(Date.new(2026, 11, 30))
      expect(waiver).to be_posted
      expect(waiver).to be_active

      expect(tenancy.balance_cents).to eq(0)
      expect(account_balance("rental_income")).to eq(199_963)
      expect(account_balance("cash")).to eq(199_963)

      expect(rent_charge.waived_cents).to eq(37)
      expect(rent_charge.remaining_credit_cents).to eq(199_963)
    end

    it "posts a balanced charge_waived entry against the charge's income account" do
      result = described_class.call(charge: rent_charge, amount: "0.37", occurred_on: Date.new(2026, 11, 30), memo: "Shortfall")
      entry = result.value!.data[:journal_entry]

      expect(entry.event_type).to eq("charge_waived")
      expect(entry.source).to eq(result.value!.data[:waiver])
      expect(entry.occurred_on).to eq(Date.new(2026, 11, 30))
      expect(entry.description).to eq("Shortfall")

      lines = entry.postings.map { |p| [ p.account.key, p.amount_cents, p.tenancy_id ] }
      expect(lines).to contain_exactly(
        [ "rental_income", 37, tenancy.id ],
        [ "tenant_receivable", -37, tenancy.id ]
      )
    end

    it "describes the entry by the charge when no memo is given" do
      result = described_class.call(charge: rent_charge, amount_cents: 37, occurred_on: "2026-11-30", memo: "  ")

      expect(result).to be_success
      expect(result.value!.data[:waiver].memo).to be_nil
      expect(result.value!.data[:journal_entry].description).to eq("Forgave $0.37 of November 2026 Rent")
    end

    it "accepts a numeric or BigDecimal amount, a timestamp date, and strips memo whitespace" do
      result = described_class.call(
        charge: rent_charge,
        amount: BigDecimal("0.37"),
        occurred_on: Time.zone.local(2026, 11, 30, 14, 30),
        memo: "  Shortfall across split payments  "
      )
      expect(result).to be_success
      waiver = result.value!.data[:waiver]
      expect(waiver.amount_cents).to eq(37)
      expect(waiver.occurred_on).to eq(Date.new(2026, 11, 30))
      expect(waiver.memo).to eq("Shortfall across split payments")
    end

    it "accepts a float amount" do
      result = described_class.call(charge: rent_charge, amount: 0.37, occurred_on: Date.new(2026, 11, 30))
      expect(result).to be_success
      expect(result.value!.data[:waiver].amount_cents).to eq(37)
    end

    it "rejects forgiving more than the tenant owes" do
      result = described_class.call(charge: rent_charge, amount: "0.38", occurred_on: Date.new(2026, 11, 30))

      expect(result).to be_failure
      expect(result.failure.code).to eq(:exceeds_tenancy_balance)
      expect(result.failure.error).to include("$0.37")
      expect(ChargeWaiver.count).to eq(0)
    end

    it "rejects a backdated forgiveness that a later payment already covered" do
      pay(37, Date.new(2026, 12, 2))

      result = described_class.call(charge: rent_charge, amount: "0.37", occurred_on: Date.new(2026, 11, 30))

      expect(result).to be_failure
      expect(result.failure.code).to eq(:exceeds_tenancy_balance)
      expect(tenancy.balance_cents).to eq(0)
    end

    it "rejects a backdated forgiveness when an intervening payment settled the balance before a later charge" do
      nov_charge = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1)
      ).value!.data[:charge]
      # Pay off the November rent + November $100 charge on Nov 5.
      pay(10_037, Date.new(2026, 11, 5))
      # Add a December $100 charge so today's balance is positive again ($100).
      Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 12, 1)
      )

      result = described_class.call(charge: nov_charge, amount: "1.00", occurred_on: Date.new(2026, 11, 2))

      expect(result).to be_failure
      expect(result.failure.code).to eq(:exceeds_tenancy_balance)
      expect(result.failure.error).to include("$0.00")
      expect(tenancy.balance_cents).to eq(10_000)
    end

    it "caps a backdated forgiveness at the lowest intervening balance" do
      nov_charge = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1)
      ).value!.data[:charge]
      # Nov 5 payment drops balance from $100.37 to $40.00, then Dec 1 charge raises it to $140.00.
      pay(6_037, Date.new(2026, 11, 5))
      Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 12, 1)
      )

      too_much = described_class.call(charge: nov_charge, amount: "40.01", occurred_on: Date.new(2026, 11, 2))
      expect(too_much).to be_failure
      expect(too_much.failure.code).to eq(:exceeds_tenancy_balance)
      expect(too_much.failure.error).to include("$40.00")

      exact = described_class.call(charge: nov_charge, amount: "40.00", occurred_on: Date.new(2026, 11, 2))
      expect(exact).to be_success
      expect(tenancy.balance_cents(as_of: Date.new(2026, 11, 5))).to eq(0)
      expect(tenancy.balance_cents).to eq(10_000)
    end

    it "allows several forgiveness entries up to the balance owed" do
      first = described_class.call(charge: rent_charge, amount: "0.20", occurred_on: Date.new(2026, 11, 30))
      second = described_class.call(charge: rent_charge, amount: "0.17", occurred_on: Date.new(2026, 12, 1))
      third = described_class.call(charge: rent_charge, amount: "0.01", occurred_on: Date.new(2026, 12, 1))

      expect([ first, second ]).to all(be_success)
      expect(third).to be_failure
      expect(rent_charge.waived_cents).to eq(37)
      expect(tenancy.balance_cents).to eq(0)
    end
  end

  it "credits the late fee income account when forgiving a late fee" do
    fee = Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "late_fee",
      amount_cents: 5_000,
      charge_date: Date.new(2026, 11, 6)
    ).value!.data[:charge]

    result = described_class.call(charge: fee, amount: "50.00", occurred_on: Date.new(2026, 11, 7))

    expect(result).to be_success
    expect(result.value!.data[:journal_entry].description).to eq("Forgave $50.00 of Late fee")
    expect(account_balance("late_fee_income")).to eq(0)
    expect(account_balance("rental_income")).to eq(0)
    expect(tenancy.balance_cents).to eq(0)
  end

  it "uses the posted description when the charge has none" do
    charge = Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "rent",
      amount_cents: 200_000,
      charge_date: Date.new(2026, 10, 1)
    ).value!.data[:charge]

    result = described_class.call(charge: charge, amount: "1.00", occurred_on: Date.new(2026, 10, 2))
    expect(result.value!.data[:journal_entry].description).to eq("Forgave $1.00 of Rent - October 2026")
  end

  it "falls back to the charge kind when no description is available" do
    charge = rent_charge
    allow(charge).to receive(:description).and_return(nil)
    allow(charge).to receive(:journal_entries).and_return(JournalEntry.none)

    result = described_class.call(charge: charge, amount: "1.00", occurred_on: Date.new(2026, 11, 2))
    expect(result.value!.data[:journal_entry].description).to eq("Forgave $1.00 of Rent")
  end

  it "counts deposit applications against what is left of the charge" do
    other = Charges::CreateService.call(
      tenancy: tenancy,
      charge_kind: "other",
      amount_cents: 50_000,
      charge_date: Date.new(2026, 11, 1),
      description: "Damage repair"
    ).value!.data[:charge]
    deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 100_000)
    SecurityDepositTransactions::ReceiveService.call(security_deposit: deposit, party: party, amount_cents: 100_000, occurred_on: Date.new(2026, 1, 1))
    SecurityDepositTransactions::ApplyService.call(security_deposit: deposit, charge: other, amount_cents: 49_990, occurred_on: Date.new(2026, 11, 2))

    over = described_class.call(charge: other, amount_cents: 11, occurred_on: Date.new(2026, 11, 3))
    expect(over).to be_failure
    expect(over.failure.code).to eq(:exceeds_charge_capacity)
    expect(over.failure.error).to include("$0.10")

    exact = described_class.call(charge: other, amount_cents: 10, occurred_on: Date.new(2026, 11, 3))
    expect(exact).to be_success
    expect(other.remaining_credit_cents).to eq(0)
  end

  describe "input validation" do
    before { rent_charge }

    it "rejects a charge that is not a persisted record" do
      result = described_class.call(charge: Charge.new, amount: "1.00", occurred_on: Date.new(2026, 11, 2))
      expect(result.failure.code).to eq(:invalid_charge)
    end

    it "rejects zero, negative, malformed, and missing amounts" do
      [ "0", "-1.00", "abc", "1.234", "", nil ].each do |amount|
        result = described_class.call(charge: rent_charge, amount: amount, occurred_on: Date.new(2026, 11, 2))
        expect(result.failure.code).to eq(:invalid_input), "expected #{amount.inspect} to be rejected"
      end

      expect(described_class.call(charge: rent_charge, amount_cents: "37", occurred_on: Date.new(2026, 11, 2)).failure.code).to eq(:invalid_input)
    end

    it "rejects a missing or unreadable date" do
      expect(described_class.call(charge: rent_charge, amount: "1.00", occurred_on: nil).failure.error).to eq("Date is required")
      expect(described_class.call(charge: rent_charge, amount: "1.00", occurred_on: "not-a-date").failure.error).to eq("Invalid date")
    end

    it "rejects a future date" do
      result = described_class.call(charge: rent_charge, amount: "1.00", occurred_on: Date.current + 1)
      expect(result.failure.code).to eq(:invalid_date)
    end

    it "rejects a date before the charge date" do
      result = described_class.call(charge: rent_charge, amount: "1.00", occurred_on: Date.new(2026, 10, 31))
      expect(result.failure.code).to eq(:precedes_charge_date)
    end

    it "rejects a voided charge" do
      Charges::VoidService.call(charge: rent_charge)

      result = described_class.call(charge: rent_charge.reload, amount: "1.00", occurred_on: Date.new(2026, 11, 2))
      expect(result.failure.code).to eq(:invalid_charge_state)
    end
  end

  it "rolls back the forgiveness when the ledger posting fails" do
    rent_charge
    allow(Accounting::PostEntryService).to receive(:call).and_return(
      ServiceResult.failure(error: "Ledger unavailable", code: :posting_failed)
    )

    result = described_class.call(charge: rent_charge, amount: "1.00", occurred_on: Date.new(2026, 11, 2))

    expect(result.failure.code).to eq(:posting_failed)
    expect(ChargeWaiver.count).to eq(0)
  end

  context "concurrent requests" do
    self.use_transactional_tests = false

    after do
      ActiveRecord::Tasks::DatabaseTasks.truncate_all
    end

    it "serializes concurrent forgiveness across different charges against the tenancy balance" do
      charge_a = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1), description: "Charge A"
      ).value!.data[:charge]
      charge_b = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 2), description: "Charge B"
      ).value!.data[:charge]
      pay(15_000, Date.new(2026, 11, 5))
      expect(tenancy.balance_cents).to eq(5_000)

      in_first_tx = Queue.new
      allow(Accounting::PostEntryService).to receive(:call).and_wrap_original do |original, **kwargs|
        if Thread.current[:hold_before_post]
          in_first_tx.push(true)
          sleep 0.15
        end
        original.call(**kwargs)
      end

      res_a = nil
      res_b = nil

      t1 = Thread.new do
        Thread.current[:hold_before_post] = true
        ActiveRecord::Base.connection_pool.with_connection do
          res_a = described_class.call(charge: Charge.find(charge_a.id), amount_cents: 5_000, occurred_on: Date.new(2026, 11, 10))
        end
      end

      t2 = Thread.new do
        in_first_tx.pop
        ActiveRecord::Base.connection_pool.with_connection do
          res_b = described_class.call(charge: Charge.find(charge_b.id), amount_cents: 5_000, occurred_on: Date.new(2026, 11, 10))
        end
      end

      [ t1, t2 ].each(&:join)

      expect([ res_a.success?, res_b.success? ].count(true)).to eq(1)
      failed = [ res_a, res_b ].find(&:failure?)
      expect(failed.failure.code).to eq(:exceeds_tenancy_balance)
      expect(tenancy.balance_cents).to eq(0)
      expect(ChargeWaiver.active.sum(:amount_cents)).to eq(5_000)
    end

    it "serializes concurrent forgiveness and deposit application on sibling charges" do
      charge_a = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1), description: "Charge A"
      ).value!.data[:charge]
      charge_b = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 2), description: "Charge B"
      ).value!.data[:charge]
      pay(15_000, Date.new(2026, 11, 5))

      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 10_000)
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit, party: party, amount_cents: 10_000, occurred_on: Date.new(2026, 1, 1)
      ).value!
      expect(tenancy.balance_cents).to eq(5_000)

      in_first_tx = Queue.new
      allow(Accounting::PostEntryService).to receive(:call).and_wrap_original do |original, **kwargs|
        if Thread.current[:hold_before_post]
          in_first_tx.push(true)
          sleep 0.15
        end
        original.call(**kwargs)
      end

      waiver_res = nil
      apply_res = nil

      t1 = Thread.new do
        Thread.current[:hold_before_post] = true
        ActiveRecord::Base.connection_pool.with_connection do
          waiver_res = described_class.call(charge: Charge.find(charge_a.id), amount_cents: 5_000, occurred_on: Date.new(2026, 11, 10))
        end
      end

      t2 = Thread.new do
        in_first_tx.pop
        ActiveRecord::Base.connection_pool.with_connection do
          apply_res = SecurityDepositTransactions::ApplyService.call(
            security_deposit: SecurityDeposit.find(deposit.id),
            charge: Charge.find(charge_b.id),
            amount_cents: 5_000,
            occurred_on: Date.new(2026, 11, 10)
          )
        end
      end

      [ t1, t2 ].each(&:join)

      expect([ waiver_res.success?, apply_res.success? ].count(true)).to eq(1)
      failed = [ waiver_res, apply_res ].find(&:failure?)
      expect(failed.failure.code).to eq(:exceeds_tenancy_balance)
      expect(tenancy.balance_cents).to eq(0)
    end

    it "does not deadlock between concurrent deposit receive and deposit apply on the same tenancy" do
      charge = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1), description: "Charge A"
      ).value!.data[:charge]
      deposit = create(:security_deposit, tenancy: tenancy, required_amount_cents: 10_000)
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit, party: party, amount_cents: 5_000, occurred_on: Date.new(2026, 1, 1)
      ).value!

      in_first_tx = Queue.new
      allow(Accounting::PostEntryService).to receive(:call).and_wrap_original do |original, **kwargs|
        if Thread.current[:hold_before_post]
          in_first_tx.push(true)
          sleep 0.15
        end
        original.call(**kwargs)
      end

      receive_res = nil
      apply_res = nil

      t1 = Thread.new do
        Thread.current[:hold_before_post] = true
        ActiveRecord::Base.connection_pool.with_connection do
          receive_res = SecurityDepositTransactions::ReceiveService.call(
            security_deposit: SecurityDeposit.find(deposit.id),
            party: Party.find(party.id),
            amount_cents: 5_000,
            occurred_on: Date.new(2026, 11, 5)
          )
        end
      end

      t2 = Thread.new do
        in_first_tx.pop
        ActiveRecord::Base.connection_pool.with_connection do
          apply_res = SecurityDepositTransactions::ApplyService.call(
            security_deposit: SecurityDeposit.find(deposit.id),
            charge: Charge.find(charge.id),
            amount_cents: 5_000,
            occurred_on: Date.new(2026, 11, 10)
          )
        end
      end

      [ t1, t2 ].each(&:join)

      expect(receive_res).to be_success
      expect(apply_res).to be_success
      expect(deposit.reload.held_cents).to eq(5_000)
      expect(tenancy.balance_cents).to eq(5_000)
    end

    it "does not deadlock between concurrent charge void and forgiveness on the same charge" do
      charge = Charges::CreateService.call(
        tenancy: tenancy, charge_kind: "other", amount_cents: 10_000, charge_date: Date.new(2026, 11, 1), description: "Charge A"
      ).value!.data[:charge]

      in_first_tx = Queue.new
      allow(Accounting::ReverseEntryService).to receive(:call).and_wrap_original do |original, **kwargs|
        if Thread.current[:hold_before_reverse]
          in_first_tx.push(true)
          sleep 0.15
        end
        original.call(**kwargs)
      end

      void_res = nil
      waiver_res = nil

      t1 = Thread.new do
        Thread.current[:hold_before_reverse] = true
        ActiveRecord::Base.connection_pool.with_connection do
          void_res = Charges::VoidService.call(charge: Charge.find(charge.id))
        end
      end

      t2 = Thread.new do
        in_first_tx.pop
        ActiveRecord::Base.connection_pool.with_connection do
          waiver_res = described_class.call(
            charge: Charge.find(charge.id),
            amount_cents: 5_000,
            occurred_on: Date.new(2026, 11, 10)
          )
        end
      end

      [ t1, t2 ].each(&:join)

      expect(void_res).to be_success
      expect(waiver_res).to be_failure
      expect(waiver_res.failure.code).to eq(:invalid_charge_state)
      expect(tenancy.balance_cents).to eq(0)
    end
  end
end
