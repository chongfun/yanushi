require "rails_helper"

RSpec.describe "Split Expenses (PITI, Escrow Disbursements, Multi-Property)", type: :service do
  let(:entity) { create(:entity) }
  let(:prop_a) { create(:property, entity: entity, address: "100 Main St") }
  let(:unit_a1) { create(:rentable_unit, property: prop_a, name: "Unit A1") }
  let(:unit_a2) { create(:rentable_unit, property: prop_a, name: "Unit A2") }
  let(:prop_b) { create(:property, entity: entity, address: "200 Oak Ave") }
  let(:unit_b1) { create(:rentable_unit, property: prop_b, name: "Unit B1") }
  let(:party_a) { create(:party, entity: entity, display_name: "Alice Tenant") }
  let(:party_b) { create(:party, entity: entity, display_name: "Bob Tenant") }
  let!(:tenancy_a) do
    t = create(:tenancy, rentable_unit: unit_a1)
    create(:tenancy_party, tenancy: t, party: party_a)
    t
  end
  let!(:tenancy_b) do
    t = create(:tenancy, rentable_unit: unit_b1)
    create(:tenancy_party, tenancy: t, party: party_b)
    t
  end
  let(:operating) { entity.default_operating_account }
  let(:escrow_asset) { entity.accounts.find_by!(key: "escrow_asset") }
  let(:mortgage_payable) { entity.accounts.find_by!(key: "mortgage_payable") }

  describe "Mortgage PITI split and lender escrow disbursement" do
    it "posts PITI to principal, interest, and escrow_asset, then allows property tax disbursement from escrow_asset" do
      piti_res = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.new(2026, 2, 1),
        amount: "2500.00",
        vendor_name: "Wells Fargo Home Mortgage",
        description: "February PITI",
        lines: [
          { property: prop_a, line_kind: "mortgage_principal", amount: "800.00", memo: "Principal" },
          { property: prop_a, line_kind: "mortgage_interest", amount: "1200.00", memo: "Interest" },
          { property: prop_a, line_kind: "escrow_funding", amount: "500.00", memo: "Escrow" }
        ]
      )
      expect(piti_res).to be_success

      piti = piti_res.value!.data[:expense]
      entry = piti_res.value!.data[:journal_entry]
      expect(piti.split?).to be(true)
      expect(piti.property).to eq(prop_a)
      expect(piti.expense_kind).to be_nil
      expect(piti.expense_lines.count).to eq(3)
      expect(entry.postings.count).to eq(4)
      expect(entry.postings.sum(:amount_cents)).to eq(0)

      expect(entry.postings.find_by!(account: mortgage_payable).amount_cents).to eq(80_000)
      expect(entry.postings.find_by!(account: entity.accounts.find_by!(key: "expense_mortgage_interest")).amount_cents).to eq(120_000)
      expect(entry.postings.find_by!(account: escrow_asset).amount_cents).to eq(50_000)
      expect(entry.postings.find_by!(account: operating).amount_cents).to eq(-250_000)

      # Lender disburses property taxes from escrow_asset
      disb_res = Expenses::CreateService.call(
        property: prop_a,
        expense_kind: "taxes",
        payment_account: escrow_asset,
        amount: "400.00",
        paid_on: Date.new(2026, 4, 15),
        vendor_name: "County Tax Collector"
      )
      expect(disb_res).to be_success
      disb_entry = disb_res.value!.data[:journal_entry]
      expect(disb_entry.postings.find_by!(account: escrow_asset).amount_cents).to eq(-40_000)

      # ActivityProjector shows -400.00 for escrow disbursement and -2500.00 for PITI
      rows = Accounting::PropertyLedgerQuery.call(property: prop_a, year: 2026)
      amounts_by_vendor = rows.each_with_object({}) { |r, h| h[r.source.vendor_name] = r.amount_cents }
      expect(amounts_by_vendor["Wells Fargo Home Mortgage"]).to eq(-250_000)
      expect(amounts_by_vendor["County Tax Collector"]).to eq(-40_000)

      # Remaining escrow balance = +500 - 400 = +100
      escrow_balance = escrow_asset.postings.sum(:amount_cents)
      expect(escrow_balance).to eq(10_000)
    end
  end

  describe "Multi-property shared expense & reimbursement allocation" do
    it "allocates shared expense across properties, scopes reimbursements by property, and corrects split lines" do
      shared_res = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.new(2026, 3, 1),
        amount: "1000.00",
        vendor_name: "Umbrella Insurance Co",
        lines: [
          { property: prop_a, rentable_unit: unit_a1, line_kind: "insurance", amount: "600.00", memo: "Prop A" },
          { property: prop_b, line_kind: "insurance", amount: "400.00", memo: "Prop B" }
        ]
      )
      expect(shared_res).to be_success

      shared = shared_res.value!.data[:expense]
      expect(shared.split?).to be(true)
      expect(shared.property).to be_nil
      expect(shared.expense_kind).to eq("insurance")
      expect(shared.property_label).to eq("Multiple properties (2)")
      expect(shared.covers_property?(prop_a.id)).to be(true)
      expect(shared.eligible_tenancies).to include(tenancy_a, tenancy_b)

      # Property A summary & ledger show ONLY $600; Property B shows ONLY $400
      sum_a = Accounting::PropertySummaryQuery.call(property: prop_a, year: 2026)
      sum_b = Accounting::PropertySummaryQuery.call(property: prop_b, year: 2026)
      expect(sum_a.operating_expenses_cents).to eq(60_000)
      expect(sum_a.net_cash_movement_cents).to eq(-60_000)
      expect(sum_b.operating_expenses_cents).to eq(40_000)
      expect(sum_b.net_cash_movement_cents).to eq(-40_000)

      ledger_a = Accounting::PropertyLedgerQuery.call(property: prop_a, year: 2026)
      expect(ledger_a.first.amount_cents).to eq(-60_000)

      # Reimbursement for Tenant A is capped at $600 (Prop A's allocation)
      over_reimb = Charges::CreateReimbursementService.call(
        expense: shared,
        tenancy: tenancy_a,
        amount: "700.00"
      )
      expect(over_reimb).to be_failure
      expect(over_reimb.failure.code).to eq(:exceeds_expense_amount)

      # Unit A2 cannot reimburse a line scoped strictly to Unit A1
      t_a2 = create(:tenancy, rentable_unit: unit_a2)
      unit_err = Charges::CreateReimbursementService.call(expense: shared, tenancy: t_a2, amount: "100.00")
      expect(unit_err).to be_failure
      expect(unit_err.failure.code).to eq(:unit_mismatch)

      ok_reimb = Charges::CreateReimbursementService.call(
        expense: shared,
        tenancy: tenancy_a,
        amount: "500.00"
      )
      expect(ok_reimb).to be_success

      # Correction that keeps Prop A >= $500 succeeds and restates reimbursement
      cor_ok = Expenses::CorrectService.call(
        expense: shared,
        entity: entity,
        paid_on: Date.new(2026, 3, 2),
        lines: [
          { property_id: prop_a.id, rentable_unit_id: unit_a1.id, line_kind: "insurance", amount: "550.00" },
          { property_id: prop_b.id, line_kind: "insurance", amount: "450.00" }
        ]
      )
      expect(cor_ok).to be_success
      rep = cor_ok.value!.data[:replacement]
      expect(rep.reimbursement_charges.active.sum(:amount_cents)).to eq(50_000)

      # Idempotency check on superseded split expense
      idem = Expenses::CorrectService.call(
        expense: shared.reload,
        entity: entity,
        paid_on: Date.new(2026, 3, 2),
        lines: [
          { property_id: prop_a.id, rentable_unit_id: unit_a1.id, line_kind: "insurance", amount: "550.00" },
          { property_id: prop_b.id, line_kind: "insurance", amount: "450.00" }
        ]
      )
      expect(idem).to be_success

      # Correction dropping Prop A below active reimbursement cap is rejected
      cor_low = Expenses::CorrectService.call(
        expense: rep,
        entity: entity,
        lines: [
          { property_id: prop_a.id, rentable_unit_id: unit_a1.id, line_kind: "insurance", amount: "400.00" },
          { property_id: prop_b.id, line_kind: "insurance", amount: "600.00" }
        ]
      )
      expect(cor_low).to be_failure
      expect(cor_low.failure.code).to eq(:exceeds_expense_amount)

      # Header-only correction preserves split lines automatically
      cor_header = Expenses::CorrectService.call(expense: rep, entity: entity, vendor_name: "Renamed Insurer")
      expect(cor_header).to be_success
      rep2 = cor_header.value!.data[:replacement]
      expect(rep2.expense_lines.count).to eq(2)
      expect(rep2.vendor_name).to eq("Renamed Insurer")

      # Correction removing reimbursed property or excluding reimbursed unit fails cleanly
      expect(Expenses::CorrectService.call(
        expense: rep2, entity: entity,
        lines: [ { property_id: prop_b.id, line_kind: "insurance", amount: "1000.00" } ]
      ).failure.code).to eq(:property_mismatch)

      expect(Expenses::CorrectService.call(
        expense: rep2, entity: entity,
        lines: [ { property_id: prop_a.id, rentable_unit_id: unit_a2.id, line_kind: "insurance", amount: "1000.00" } ]
      ).failure.code).to eq(:unit_mismatch)

      # Active forgiveness blocks split correction; once voided, reverting to single-line with lines: nil works
      reimb = rep2.reimbursement_charges.active.first!
      waiver_res = ChargeWaivers::CreateService.call(charge: reimb, amount: "100.00", occurred_on: Date.current, memo: "Credit")
      expect(waiver_res).to be_success
      expect(Expenses::CorrectService.call(
        expense: rep2, entity: entity, vendor_name: "Blocked"
      ).failure.code).to eq(:active_waivers)
      ChargeWaivers::VoidService.call(waiver: waiver_res.value!.data[:waiver])

      # Explicit lines: nil reverts a split expense back to a single-line expense
      single_rev = Expenses::CorrectService.call(
        expense: rep2, entity: entity, property: prop_a, rentable_unit: unit_a1,
        expense_kind: "insurance", amount: "600.00", lines: nil
      )
      expect(single_rev).to be_success
      expect(single_rev.value!.data[:replacement].split?).to be(false)
    end

    it "validates split line totals, categories, ownership, unit matching, and correction errors" do
      expect(Expenses::CreateService.call(
        entity: nil, payment_account: operating, paid_on: Date.current,
        lines: [ { property_id: prop_a.id, line_kind: "repairs", amount: "100.00" } ]
      )).to be_success

      expect(Expenses::CreateService.call(
        entity: nil, payment_account: operating, paid_on: Date.current,
        lines: [ { property_id: 999_999, line_kind: "repairs", amount: "100.00" } ]
      ).failure.code).to eq(:invalid_input)

      expect(Expenses::CreateService.call(
        entity: entity, payment_account: operating, paid_on: Date.current,
        lines: [ "not-a-hash" ]
      ).failure.code).to eq(:invalid_input)

      expect(Expenses::CreateService.call(
        entity: entity, payment_account: operating, paid_on: Date.current,
        lines: [ { property_id: 999_999, line_kind: "repairs", amount: "100.00" } ]
      ).failure.code).to eq(:invalid_input)

      expect(Expenses::CreateService.call(
        entity: entity, payment_account_id: 999_999, paid_on: Date.current,
        lines: [ { property: prop_a, line_kind: "repairs", amount: "100.00" } ]
      ).failure.code).to eq(:validation_error)

      expect(Expenses::CreateService.call(
        entity: entity, payment_account: operating, paid_on: Date.current,
        amount: "0", lines: [ { property: prop_a, line_kind: "repairs", amount: "100.00" } ]
      ).failure.code).to eq(:invalid_amount)

      expect(Expenses::CreateService.call(
        entity: entity, payment_account: operating, paid_on: Date.current,
        lines: [ { property: prop_a, rentable_unit_id: 999_999, line_kind: "repairs", amount: "100.00" } ]
      ).failure.code).to eq(:property_mismatch)

      expect(Expenses::CreateService.call(
        entity: entity, payment_account: operating, paid_on: Date.current,
        lines: [ { property: prop_a, rentable_unit: unit_b1, line_kind: "repairs", amount: "100.00" } ]
      ).failure.code).to eq(:property_mismatch)

      expect(Expenses::CreateService.call(
        entity: entity, payment_account: operating, paid_on: Date.current,
        lines: [ { property: prop_a, line_kind: "repairs", amount: "0" } ]
      ).failure.code).to eq(:invalid_amount)

      mismatch_total = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.current,
        amount: "500.00",
        lines: [
          { property: prop_a, line_kind: "repairs", amount: "200.00" },
          { property: prop_b, line_kind: "repairs", amount: "200.00" }
        ]
      )
      expect(mismatch_total).to be_failure
      expect(mismatch_total.failure.code).to eq(:split_total_mismatch)

      bad_kind = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.current,
        lines: [ { property: prop_a, line_kind: "bogus_kind", amount: "100.00" } ]
      )
      expect(bad_kind).to be_failure
      expect(bad_kind.failure.code).to eq(:invalid_expense_kind)

      foreign_prop = create(:property)
      foreign_res = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.current,
        lines: [ { property: foreign_prop, line_kind: "repairs", amount: "100.00" } ]
      )
      expect(foreign_res).to be_failure
      expect(foreign_res.failure.code).to eq(:ownership_mismatch)

      # CorrectService split validation branches
      base = Expenses::CreateService.call(
        property: prop_a, expense_kind: "repairs", paid_on: Date.current, amount: "100.00"
      ).value!.data[:expense]

      expect(Expenses::CorrectService.call(expense: base, entity: entity, lines: []).failure.code).to eq(:invalid_input)
      expect(Expenses::CorrectService.call(expense: base, entity: entity, lines: [ "bad" ]).failure.code).to eq(:invalid_input)
      expect(Expenses::CorrectService.call(expense: base, entity: entity, lines: [ { property_id: 999_999, line_kind: "repairs", amount: "100.00" } ]).failure.code).to eq(:invalid_input)
      expect(Expenses::CorrectService.call(expense: base, entity: entity, lines: [ { property: foreign_prop, line_kind: "repairs", amount: "100.00" } ]).failure.code).to eq(:ownership_mismatch)
      expect(Expenses::CorrectService.call(expense: base, entity: entity, lines: [ { property: prop_a, rentable_unit_id: 999_999, line_kind: "repairs", amount: "100.00" } ]).failure.code).to eq(:property_mismatch)
      expect(Expenses::CorrectService.call(expense: base, entity: entity, lines: [ { property: prop_a, rentable_unit: unit_b1, line_kind: "repairs", amount: "100.00" } ]).failure.code).to eq(:property_mismatch)
      expect(Expenses::CorrectService.call(expense: base, entity: entity, lines: [ { property: prop_a, line_kind: "bad", amount: "100.00" } ]).failure.code).to eq(:invalid_expense_kind)
      expect(Expenses::CorrectService.call(expense: base, entity: entity, lines: [ { property: prop_a, line_kind: "repairs", amount: "0" } ]).failure.code).to eq(:invalid_amount)
      expect(Expenses::CorrectService.call(expense: base, entity: entity, amount: "50.00", lines: [ { property: prop_a, line_kind: "repairs", amount: "100.00" } ]).failure.code).to eq(:split_total_mismatch)

      # Voided split expense & ActivityProjector per-property vs portfolio reversal projection
      split_for_void = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.new(2026, 6, 1),
        lines: [
          { property: prop_a, rentable_unit: unit_a1, line_kind: "repairs", amount: "200.00" },
          { property: prop_b, rentable_unit: unit_b1, line_kind: "repairs", amount: "300.00" }
        ]
      ).value!.data[:expense]
      expect(split_for_void.eligible_tenancies).to include(tenancy_a, tenancy_b)
      expect(Expenses::VoidService.call(expense: split_for_void, entity: entity)).to be_success

      prop_rows = Accounting::PropertyLedgerQuery.call(property: prop_a, year: 2026)
      expect(prop_rows.any?(&:reversal)).to be(true)
      portfolio_rows = Accounting::PortfolioActivityQuery.call(entity: entity, year: 2026).rows
      expect(portfolio_rows.any?(&:reversal)).to be(true)

      # CreateService ownership_mismatch & line property fallback from top-level property
      foreign_p = create(:property)
      expect(Expenses::CreateService.call(
        entity: entity, property: foreign_p, expense_kind: "repairs", paid_on: Date.current, amount: "50.00"
      ).failure.code).to eq(:ownership_mismatch)

      expect(Expenses::CreateService.call(
        entity: entity, property: prop_a, payment_account: operating, paid_on: Date.current,
        lines: [ { line_kind: "repairs", amount: "80.00" } ]
      )).to be_success

      # Two lines across different units on the same property clear top-level rentable_unit_id
      multi_unit = Expenses::CreateService.call(
        entity: entity, payment_account: operating, paid_on: Date.current,
        lines: [
          { property: prop_a, rentable_unit: unit_a1, line_kind: "repairs", amount: "40.00" },
          { property: prop_a, rentable_unit: unit_a2, line_kind: "repairs", amount: "60.00" }
        ]
      )
      expect(multi_unit).to be_success
      expect(multi_unit.value!.data[:expense].rentable_unit_id).to be_nil

      # ActivityProjector fallback when expense_posted entry has non-payment credit account
      equity = entity.accounts.find_by!(key: "opening_balance_equity")
      manual_res = Accounting::PostEntryService.call(
        entity: entity,
        source: prop_a,
        event_type: "expense_posted",
        occurred_on: Date.current,
        description: "Opening adjustment",
        postings: [
          Accounting::PostingSpec.new(account_key: "expense_repairs", amount_cents: 2500, property: prop_a),
          Accounting::PostingSpec.new(account: equity, amount_cents: -2500, property: prop_a)
        ]
      )
      expect(manual_res).to be_success
      projected = Accounting::ActivityProjector.project(manual_res.value!.data[:journal_entry], property_id: prop_a.id)
      expect(projected.amount_cents).to eq(-2500)
    end

    it "tracks reimbursement caps per unit and shared pool across creation, correction, and portfolio filtering" do
      t_a2 = create(:tenancy, rentable_unit: unit_a2)

      # Two distinct unit allocations ($100 each) + $50 shared on prop_a
      exp = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.new(2026, 4, 1),
        amount: "250.00",
        lines: [
          { property: prop_a, rentable_unit: unit_a1, line_kind: "repairs", amount: "100.00" },
          { property: prop_a, rentable_unit: unit_a2, line_kind: "repairs", amount: "100.00" },
          { property: prop_a, line_kind: "repairs", amount: "50.00" }
        ]
      ).value!.data[:expense]

      expect(exp.remaining_reimbursable_cents_for_property(prop_a.id)).to eq(25_000)
      expect(exp.remaining_reimbursable_cents_for_property(nil)).to eq(0)

      # Reimbursing Unit A1 for $100 leaves Unit A2 with its own $100 + $50 shared pool
      expect(Charges::CreateReimbursementService.call(expense: exp, tenancy: tenancy_a, amount: "100.00")).to be_success
      expect(exp.remaining_reimbursable_cents_for_property(prop_a.id, unit_a2.id)).to eq(15_000)
      expect(exp.remaining_reimbursable_cents_for_property(prop_a.id)).to eq(15_000)

      # Unit A2 takes its $100 + $30 of the $50 shared pool; Unit A1 only has $20 of shared left
      expect(Charges::CreateReimbursementService.call(expense: exp, tenancy: t_a2, amount: "130.00")).to be_success
      expect(exp.remaining_reimbursable_cents_for_property(prop_a.id, unit_a1.id)).to eq(2_000)
      expect(Charges::CreateReimbursementService.call(expense: exp, tenancy: tenancy_a, amount: "30.00").failure.code).to eq(:exceeds_expense_amount)
      expect(Charges::CreateReimbursementService.call(expense: exp, tenancy: tenancy_a, amount: "20.00")).to be_success

      # Split correction rejecting underfunded unit allocation
      underfunded_unit = Expenses::CorrectService.call(
        expense: exp,
        entity: entity,
        lines: [
          { property: prop_a, rentable_unit: unit_a1, line_kind: "repairs", amount: "50.00" },
          { property: prop_a, rentable_unit: unit_a2, line_kind: "repairs", amount: "200.00" }
        ]
      )
      expect(underfunded_unit).to be_failure
      expect(underfunded_unit.failure.code).to eq(:exceeds_expense_amount)

      # Split correction rejecting shared-pool overflow across two reimbursed units
      # (A1 has $120 reimbursed, A2 has $130 reimbursed; each fits 100+40=140 individually,
      #  but combined overflow is 20+30=50 > 40 shared_cap)
      shared_overflow = Expenses::CorrectService.call(
        expense: exp,
        entity: entity,
        lines: [
          { property: prop_a, rentable_unit: unit_a1, line_kind: "repairs", amount: "100.00" },
          { property: prop_a, rentable_unit: unit_a2, line_kind: "repairs", amount: "100.00" },
          { property: prop_a, line_kind: "repairs", amount: "40.00" }
        ]
      )
      expect(shared_overflow).to be_failure
      expect(shared_overflow.failure.code).to eq(:exceeds_expense_amount)

      # PortfolioActivityQuery forwards string property_id into ActivityProjector (standard + reversal)
      shared = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.new(2026, 7, 1),
        amount: "1000.00",
        vendor_name: "Shared Filter Co",
        lines: [
          { property: prop_a, line_kind: "insurance", amount: "600.00" },
          { property: prop_b, line_kind: "insurance", amount: "400.00" }
        ]
      ).value!.data[:expense]
      Expenses::VoidService.call(expense: shared, entity: entity)

      filtered_rows = Accounting::PortfolioActivityQuery.call(entity: entity, year: 2026, property_id: prop_a.id.to_s).rows
      shared_rows = filtered_rows.select { |r| r.source == shared || r.journal_entry.reversal_of&.source == shared }
      expect(shared_rows.find { |r| !r.reversal }.amount_cents).to eq(-60_000)
      expect(shared_rows.find { |r| !r.reversal }.property).to eq(prop_a)
      expect(shared_rows.find(&:reversal).amount_cents).to eq(60_000)
      expect(shared_rows.find(&:reversal).property).to eq(prop_a)

      unfiltered_rows = Accounting::PortfolioActivityQuery.call(entity: entity, year: 2026).rows
      unfiltered_std = unfiltered_rows.find { |r| r.source == shared && !r.reversal }
      expect(unfiltered_std.amount_cents).to eq(-100_000)
    end

    it "enforces property, unit, and shared-pool caps when correcting reimbursement charges" do
      t_a2 = create(:tenancy, rentable_unit: unit_a2)

      shared = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.new(2026, 3, 1),
        amount: "1000.00",
        lines: [
          { property: prop_a, line_kind: "insurance", amount: "600.00" },
          { property: prop_b, line_kind: "insurance", amount: "400.00" }
        ]
      ).value!.data[:expense]

      reimb_a = Charges::CreateReimbursementService.call(expense: shared, tenancy: tenancy_a, amount: "100.00").value!.data[:charge]

      # Reject correcting beyond Property A's $600 allocation
      expect(Charges::CorrectService.call(charge: reimb_a, amount: "1000.00").failure.code).to eq(:exceeds_expense_amount)
      expect(Charges::CorrectService.call(charge: reimb_a, amount: "650.00").failure.code).to eq(:exceeds_expense_amount)

      # Allow correcting up to Property A's full $600 allocation (excluding the replaced $100 charge)
      ok_cor = Charges::CorrectService.call(charge: reimb_a, amount: "600.00")
      expect(ok_cor).to be_success
      expect(ok_cor.value!.data[:replacement].amount_cents).to eq(60_000)

      # Unit-scoped split expense with shared pool ($100 A1, $100 A2, $50 shared)
      mixed = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.new(2026, 4, 1),
        amount: "250.00",
        lines: [
          { property: prop_a, rentable_unit: unit_a1, line_kind: "repairs", amount: "100.00" },
          { property: prop_a, rentable_unit: unit_a2, line_kind: "repairs", amount: "100.00" },
          { property: prop_a, line_kind: "repairs", amount: "50.00" }
        ]
      ).value!.data[:expense]

      c_a1 = Charges::CreateReimbursementService.call(expense: mixed, tenancy: tenancy_a, amount: "100.00").value!.data[:charge]
      Charges::CreateReimbursementService.call(expense: mixed, tenancy: t_a2, amount: "130.00")

      expect(Charges::CorrectService.call(charge: c_a1, amount: "121.00").failure.code).to eq(:exceeds_expense_amount)
      cor_a1 = Charges::CorrectService.call(charge: c_a1, amount: "120.00")
      expect(cor_a1).to be_success
      expect(cor_a1.value!.data[:replacement].amount_cents).to eq(12_000)

      # Unit-only line rejects correcting reimbursement onto another unit
      unit_only = Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.new(2026, 4, 2),
        amount: "100.00",
        lines: [
          { property: prop_a, rentable_unit: unit_a1, line_kind: "repairs", amount: "100.00" }
        ]
      ).value!.data[:expense]
      c_unit = Charges::CreateReimbursementService.call(expense: unit_only, tenancy: tenancy_a, amount: "50.00").value!.data[:charge]
      expect(Charges::CorrectService.call(charge: c_unit, tenancy: t_a2).failure.code).to eq(:unit_mismatch)
      expect(Charges::CorrectService.call(charge: c_unit, tenancy: tenancy_b).failure.code).to eq(:property_mismatch)
    end
  end

  describe "correcting split lines" do
    def create_split(*lines)
      Expenses::CreateService.call(
        entity: entity,
        payment_account: operating,
        paid_on: Date.new(2026, 5, 1),
        lines: lines
      ).value!.data[:expense]
    end

    it "blocks new lines while a security deposit is applied to the reimbursement" do
      expense = create_split(
        { property: prop_a, line_kind: "repairs", amount: "100.00" },
        { property: prop_b, line_kind: "repairs", amount: "100.00" }
      )
      reimbursement = Charges::CreateReimbursementService.call(
        expense: expense, tenancy: tenancy_a, amount: "80.00", charge_date: Date.new(2026, 5, 1)
      ).value!.data[:charge]
      deposit = create(:security_deposit, tenancy: tenancy_a, required_amount_cents: 50_000)
      SecurityDepositTransactions::ReceiveService.call(
        security_deposit: deposit, party: party_a, amount_cents: 50_000, occurred_on: Date.new(2026, 5, 1)
      )
      expect(SecurityDepositTransactions::ApplyService.call(
        security_deposit: deposit, charge: reimbursement, amount_cents: 2_000, occurred_on: Date.new(2026, 5, 2)
      )).to be_success

      result = Expenses::CorrectService.call(
        expense: expense, entity: entity,
        lines: [ { property: prop_a, line_kind: "repairs", amount: "300.00" } ]
      )

      expect(result).to be_failure
      expect(result.failure.code).to eq(:active_deposit_applications)
      expect(expense.reload).to be_active
    end

    it "rejects lines whose shared part can't cover what two units were billed beyond their own lines" do
      t_a2 = create(:tenancy, rentable_unit: unit_a2)
      expense = create_split(
        { property: prop_a, rentable_unit: unit_a1, line_kind: "repairs", amount: "100.00" },
        { property: prop_a, rentable_unit: unit_a2, line_kind: "repairs", amount: "100.00" },
        { property: prop_a, line_kind: "repairs", amount: "50.00" }
      )
      Charges::CreateReimbursementService.call(expense: expense, tenancy: tenancy_a, amount: "120.00").value!
      Charges::CreateReimbursementService.call(expense: expense, tenancy: t_a2, amount: "130.00").value!

      # Each unit fits its own line plus the $40 shared line, but together they
      # need $50 of it. The other property's line keeps the total high enough.
      lines = lambda do |shared|
        [
          { property: prop_a, rentable_unit: unit_a1, line_kind: "repairs", amount: "100.00" },
          { property: prop_a, rentable_unit: unit_a2, line_kind: "repairs", amount: "100.00" },
          { property: prop_a, line_kind: "repairs", amount: shared },
          { property: prop_b, line_kind: "repairs", amount: "200.00" }
        ]
      end

      short = Expenses::CorrectService.call(expense: expense, entity: entity, lines: lines.call("40.00"))
      expect(short).to be_failure
      expect(short.failure.code).to eq(:exceeds_expense_amount)
      expect(short.failure.error).to include("$240.00").and include("$250.00")
      expect(expense.reload).to be_active

      enough = Expenses::CorrectService.call(expense: expense, entity: entity, lines: lines.call("50.00"))
      expect(enough).to be_success
      expect(enough.value!.data[:replacement].reimbursement_charges.active.sum(:amount_cents)).to eq(25_000)
    end

    it "accepts line amounts in cents or as numbers, and rejects unreadable ones" do
      expense = create_split({ property: prop_a, line_kind: "repairs", amount: "100.00" })
      correct = ->(line) { Expenses::CorrectService.call(expense: expense, entity: entity, lines: [ { property: prop_a, line_kind: "repairs" }.merge(line) ]) }

      [ { amount_cents: "12000" }, { amount_cents: -500 }, { amount: "abc" }, { amount: "10.005" }, {} ].each do |line|
        result = correct.call(line)
        expect(result).to be_failure
        expect(result.failure.code).to eq(:invalid_amount)
      end
      expect(expense.reload).to be_active

      in_cents = correct.call(amount_cents: 12_345)
      expect(in_cents).to be_success
      expense = in_cents.value!.data[:replacement]
      expect(expense.expense_lines.pluck(:amount_cents)).to eq([ 12_345 ])

      as_number = correct.call(amount: 67.89)
      expect(as_number).to be_success
      expect(as_number.value!.data[:replacement].expense_lines.pluck(:amount_cents)).to eq([ 6_789 ])
    end

    it "asks for a property and a category before turning a split into a single expense" do
      shared = create_split(
        { property: prop_a, line_kind: "insurance", amount: "60.00" },
        { property: prop_b, line_kind: "insurance", amount: "40.00" }
      )
      no_property = Expenses::CorrectService.call(expense: shared, entity: entity, lines: nil)
      expect(no_property).to be_failure
      expect(no_property.failure.error).to eq("Property is required")

      mixed = create_split(
        { property: prop_a, line_kind: "repairs", amount: "60.00" },
        { property: prop_a, line_kind: "supplies", amount: "40.00" }
      )
      no_category = Expenses::CorrectService.call(expense: mixed, entity: entity, lines: nil)
      expect(no_category).to be_failure
      expect(no_category.failure.error).to eq("Expense category is required")
    end
  end
end
