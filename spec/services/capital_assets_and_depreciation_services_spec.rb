require "rails_helper"

RSpec.describe "CapitalAssets and DepreciationEntries Services", type: :service do
  let(:entity) { create(:entity) }
  let(:other_entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:foreign_property) { create(:property, entity: other_entity) }

  describe CapitalAssets::CreateService do
    it "posts Dr fixed_assets / Cr payment_account and validates inputs" do
      expect(described_class.call(property: nil, description: "X", asset_class: "other", placed_in_service_on: Date.current).failure.code).to eq(:invalid_input)
      expect(described_class.call(property: property, description: "  ", asset_class: "other", placed_in_service_on: Date.current).failure.code).to eq(:invalid_input)
      expect(described_class.call(property: foreign_property, entity: entity, description: "Roof", asset_class: "other", placed_in_service_on: Date.current).failure.code).to eq(:ownership_mismatch)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: "bad-date", cost: "100").failure.code).to eq(:invalid_input)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, disposed_on: "bad-date", cost: "100").failure.code).to eq(:invalid_input)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "0").failure.code).to eq(:invalid_amount)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "100", land_basis: "-10").failure.code).to eq(:invalid_amount)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "100", land_basis: "200").failure.code).to eq(:invalid_amount)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "100", recovery_years: "0").failure.code).to eq(:invalid_input)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost: "100", payment_account_id: 999_999).failure.code).to eq(:validation_error)
      expect(described_class.call(property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.current, cost_cents: "bad").failure.code).to eq(:invalid_amount)

      entity.update!(books_closed_through: Date.new(2025, 12, 31))
      expect(described_class.call(
        property: property, description: "Closed Roof", asset_class: "other",
        placed_in_service_on: Date.new(2025, 5, 1), cost: "1000", recovery_years: 10
      ).failure.code).to eq(:period_closed)
      entity.update!(books_closed_through: nil)

      res = described_class.call(
        property: property,
        description: "Rental Building Purchase",
        asset_class: "residential_building",
        placed_in_service_on: Date.new(2025, 1, 10),
        cost: "325000.00",
        land_basis: "50000.00",
        payment_account_id: entity.default_operating_account.id,
        vendor_name: "Escrow Title Co",
        external_reference: "CLOSING-2025"
      )
      expect(res).to be_success

      asset = res.value!.data[:capital_asset]
      entry = res.value!.data[:journal_entry]
      expect(asset.cost_cents).to eq(32_500_000)
      expect(asset.land_basis_cents).to eq(5_000_000)
      expect(asset.depreciable_basis_cents).to eq(27_500_000)
      expect(entry.event_type).to eq("capital_asset_acquired")
      expect(entry.postings.find_by!(account: entity.accounts.find_by!(key: "fixed_assets")).amount_cents).to eq(32_500_000)
      expect(entry.postings.find_by!(account: entity.default_operating_account).amount_cents).to eq(-32_500_000)
    end
  end

  describe "the form field a capital asset failure is about" do
    let(:base) do
      { property: property, description: "Roof", asset_class: "other", placed_in_service_on: Date.new(2025, 5, 1), cost: "100" }
    end

    def field_for(changes)
      CapitalAssets::CreateService.call(**base, **changes).failure.field
    end

    it "is named by each check" do
      expect(field_for({ description: " " })).to eq(:description)
      expect(field_for({ placed_in_service_on: "bad-date" })).to eq(:placed_in_service_on)
      expect(field_for({ cost: "0" })).to eq(:cost)
      expect(field_for({ land_basis: "-10" })).to eq(:land_basis)
      expect(field_for({ land_basis: "200" })).to eq(:land_basis)
      expect(field_for({ recovery_years: "0" })).to eq(:recovery_years)
      expect(field_for({ payment_account_id: 999_999 })).to eq(:payment_account_id)
    end

    it "is the payment account when nothing else is wrong, and none when something is" do
      retired = create(:account, :operating_cash, entity: entity, active: false)

      expect(field_for({ payment_account: retired })).to eq(:payment_account_id)
      expect(field_for({ payment_account: retired, disposed_on: "2025-01-01" })).to be_nil
    end

    it "is the date when the books are closed on it" do
      entity.update!(books_closed_through: Date.new(2025, 12, 31))

      expect(field_for({})).to eq(:placed_in_service_on)
    end
  end

  describe "DepreciationEntries & CapitalAssets lifecycle (void, correct, closed periods)" do
    let!(:asset) do
      CapitalAssets::CreateService.call(
        property: property,
        description: "New HVAC Unit",
        asset_class: "appliance_equipment",
        placed_in_service_on: Date.new(2025, 6, 1),
        cost: "5000.00"
      ).value!.data[:capital_asset]
    end

    it "creates and voids depreciation entries and blocks asset void/correct while active depreciation exists" do
      expect(DepreciationEntries::CreateService.call(capital_asset: nil, tax_year: 2025, amount: "500.00").failure.code).to eq(:invalid_input)
      expect(DepreciationEntries::CreateService.call(capital_asset: asset, entity: other_entity, tax_year: 2025, amount: "500.00").failure.code).to eq(:not_found)
      expect(DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: 1800, amount: "500.00").failure.code).to eq(:invalid_input)
      expect(DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: 2025, amount: "0").failure.code).to eq(:invalid_amount)
      expect(DepreciationEntries::CreateService.call(capital_asset: asset, tax_year: 2025, amount: "500.00", occurred_on: "bad").failure.code).to eq(:invalid_input)

      dep_res = DepreciationEntries::CreateService.call(
        capital_asset: asset,
        tax_year: 2025,
        amount_cents: 50_000,
        memo: "Half-year 5yr MACRS"
      )
      expect(dep_res).to be_success

      # Duplicate year & closed period failures
      expect(DepreciationEntries::CreateService.call(
        capital_asset: asset, tax_year: 2025, amount: 200.5, occurred_on: Date.new(2025, 12, 15)
      ).failure.code).to eq(:validation_error)

      entity.update!(books_closed_through: Date.new(2026, 12, 31))
      expect(DepreciationEntries::CreateService.call(
        capital_asset: asset, tax_year: 2026, amount: 200.5, occurred_on: Date.new(2026, 12, 31)
      ).failure.code).to eq(:period_closed)
      entity.update!(books_closed_through: nil)
      dep = dep_res.value!.data[:depreciation_entry]
      expect(asset.reload.accumulated_depreciation_cents).to eq(50_000)
      expect(asset.remaining_basis_cents).to eq(450_000)

      # Void/Correct asset blocked while active depreciation exists
      expect(CapitalAssets::VoidService.call(capital_asset: asset, entity: entity).failure.code).to eq(:active_depreciation)
      expect(CapitalAssets::CorrectService.call(capital_asset: asset, entity: entity, cost: "6000.00").failure.code).to eq(:active_depreciation)

      # Closed period blocks voiding depreciation
      entity.update!(books_closed_through: Date.new(2025, 12, 31))
      expect(DepreciationEntries::VoidService.call(depreciation_entry: dep, entity: entity).failure.code).to eq(:period_closed)
      entity.update!(books_closed_through: nil)

      expect(DepreciationEntries::VoidService.call(depreciation_entry: nil).failure.code).to eq(:invalid_input)
      expect(DepreciationEntries::VoidService.call(depreciation_entry: dep, entity: other_entity).failure.code).to eq(:not_found)
      expect(DepreciationEntries::VoidService.call(depreciation_entry: dep, entity: entity)).to be_success
      expect(dep.reload).to be_voided
      expect(DepreciationEntries::VoidService.call(depreciation_entry: dep)).to be_success

      expect(CapitalAssets::VoidService.call(capital_asset: nil).failure.code).to eq(:invalid_input)
      expect(CapitalAssets::VoidService.call(capital_asset: asset, entity: other_entity).failure.code).to eq(:not_found)
      expect(CapitalAssets::CorrectService.call(capital_asset: nil).failure.code).to eq(:invalid_input)
      expect(CapitalAssets::CorrectService.call(capital_asset: asset, entity: other_entity).failure.code).to eq(:not_found)

      entity.update!(books_closed_through: Date.new(2025, 12, 31))
      expect(CapitalAssets::VoidService.call(capital_asset: asset).failure.code).to eq(:period_closed)
      expect(CapitalAssets::CorrectService.call(capital_asset: asset, vendor_name: "Blocked").failure.code).to eq(:period_closed)
      entity.update!(books_closed_through: nil)

      # Header-only correction preserves cost/land/recovery_years
      cor_header = CapitalAssets::CorrectService.call(
        capital_asset: asset,
        entity: entity,
        vendor_name: "Updated Vendor LLC",
        external_reference: "INV-2025"
      )
      expect(cor_header).to be_success
      mid_rep = cor_header.value!.data[:replacement]
      expect(mid_rep.cost_cents).to eq(500_000)

      # Now invalid replacement rolls back cleanly
      expect(CapitalAssets::CorrectService.call(capital_asset: mid_rep, cost: "0").failure.code).to eq(:invalid_amount)

      # Correction changing cost and description
      cor_res = CapitalAssets::CorrectService.call(
        capital_asset: mid_rep.reload,
        entity: entity,
        cost: "6000.00",
        description: "Updated HVAC + Ductwork"
      )
      expect(cor_res).to be_success
      rep = cor_res.value!.data[:replacement]
      expect(mid_rep.reload).to be_voided
      expect(mid_rep).to be_superseded
      expect(rep.cost_cents).to eq(600_000)

      # Correction with only payment_account_id credits the newly selected account
      alt_account = create(:account, :operating_cash, entity: entity, name: "Reserve Checking")
      bad_acct_cor = CapitalAssets::CorrectService.call(
        capital_asset: rep.reload,
        entity: entity,
        payment_account_id: 999_999
      )
      expect(bad_acct_cor.failure.code).to eq(:validation_error)
      expect(rep.reload).not_to be_voided

      acct_id_cor = CapitalAssets::CorrectService.call(
        capital_asset: rep.reload,
        entity: entity,
        payment_account_id: alt_account.id
      )
      expect(acct_id_cor).to be_success
      acct_rep = acct_id_cor.value!.data[:replacement]
      expect(acct_rep.payment_account).to eq(alt_account)
      acct_entry = acct_id_cor.value!.data[:journal_entry]
      expect(acct_entry.postings.find_by!(account: alt_account).amount_cents).to eq(-600_000)
      expect(acct_entry.postings.find_by(account: entity.default_operating_account)).to be_nil

      # Correction with explicit payment_account object honors it
      explicit_cor = CapitalAssets::CorrectService.call(
        capital_asset: acct_rep.reload,
        entity: entity,
        payment_account: entity.default_operating_account
      )
      expect(explicit_cor).to be_success
      final_rep = explicit_cor.value!.data[:replacement]
      expect(final_rep.payment_account).to eq(entity.default_operating_account)

      expect(CapitalAssets::VoidService.call(capital_asset: final_rep, entity: entity)).to be_success
      expect(CapitalAssets::VoidService.call(capital_asset: final_rep, entity: entity)).to be_success
      expect(final_rep.reload).to be_voided
      expect(CapitalAssets::CorrectService.call(capital_asset: final_rep, cost: "7000.00").failure.code).to eq(:already_voided)
    end

    it "changes only the recovery period when that is all the correction gives" do
      result = CapitalAssets::CorrectService.call(capital_asset: asset, entity: entity, recovery_years: "7.5")

      expect(result).to be_success
      expect(result.value!.data[:replacement]).to have_attributes(
        recovery_years_tenths: 75,
        cost_cents: asset.cost_cents,
        placed_in_service_on: asset.placed_in_service_on
      )
    end

    it "preserves, updates, and clears disposed_on when correcting a capital asset" do
      disposed_asset = CapitalAssets::CreateService.call(
        property: property,
        description: "Shop Compressor",
        asset_class: "appliance_equipment",
        placed_in_service_on: Date.new(2025, 1, 15),
        disposed_on: Date.new(2025, 9, 30),
        cost: "1200.00"
      ).value!.data[:capital_asset]

      # Depreciation after disposal year is rejected without creating records
      expect do
        expect do
          after_disp_res = DepreciationEntries::CreateService.call(
            capital_asset: disposed_asset,
            tax_year: 2026,
            amount: "100.00"
          )
          expect(after_disp_res).to be_failure
          expect(after_disp_res.failure.code).to eq(:validation_error)
          expect(after_disp_res.failure.error).to include("cannot be after asset disposal year (2025)")
        end.not_to change(DepreciationEntry, :count)
      end.not_to change(JournalEntry, :count)

      # Unrelated correction omits disposed_on and preserves it
      preserved_res = CapitalAssets::CorrectService.call(
        capital_asset: disposed_asset,
        entity: entity,
        vendor_name: "New Vendor"
      )
      expect(preserved_res).to be_success
      preserved_rep = preserved_res.value!.data[:replacement]
      expect(preserved_rep.disposed_on).to eq(Date.new(2025, 9, 30))
      expect(preserved_rep.estimated_annual_depreciation_cents(2026)).to eq(0)

      # Explicit disposed_on updates it
      updated_res = CapitalAssets::CorrectService.call(
        capital_asset: preserved_rep.reload,
        entity: entity,
        disposed_on: Date.new(2025, 11, 15)
      )
      expect(updated_res).to be_success
      updated_rep = updated_res.value!.data[:replacement]
      expect(updated_rep.disposed_on).to eq(Date.new(2025, 11, 15))

      # Explicit nil clears disposed_on
      cleared_res = CapitalAssets::CorrectService.call(
        capital_asset: updated_rep.reload,
        entity: entity,
        disposed_on: nil
      )
      expect(cleared_res).to be_success
      expect(cleared_res.value!.data[:replacement].disposed_on).to be_nil
    end
  end

  context "concurrent depreciation requests" do
    self.use_transactional_tests = false

    after do
      ActiveRecord::Tasks::DatabaseTasks.truncate_all
    end

    it "serializes concurrent depreciation across different tax years against remaining basis" do
      asset = CapitalAssets::CreateService.call(
        property: property,
        description: "Water Heater",
        asset_class: "appliance_equipment",
        placed_in_service_on: Date.new(2025, 1, 15),
        cost_cents: 100_000
      ).value!.data[:capital_asset]

      in_first_tx = Queue.new
      allow(Accounting::PostEntryService).to receive(:call).and_wrap_original do |original, **kwargs|
        if Thread.current[:hold_before_post]
          in_first_tx.push(true)
          sleep 0.15
        end
        original.call(**kwargs)
      end

      res_2025 = nil
      res_2026 = nil

      t1 = Thread.new do
        Thread.current[:hold_before_post] = true
        ActiveRecord::Base.connection_pool.with_connection do
          res_2025 = DepreciationEntries::CreateService.call(
            capital_asset: CapitalAsset.find(asset.id),
            tax_year: 2025,
            amount_cents: 70_000
          )
        end
      end

      t2 = Thread.new do
        in_first_tx.pop
        ActiveRecord::Base.connection_pool.with_connection do
          res_2026 = DepreciationEntries::CreateService.call(
            capital_asset: CapitalAsset.find(asset.id),
            tax_year: 2026,
            amount_cents: 70_000
          )
        end
      end

      [ t1, t2 ].each(&:join)

      expect([ res_2025.success?, res_2026.success? ].count(true)).to eq(1)
      failed = [ res_2025, res_2026 ].find(&:failure?)
      expect(failed.failure.code).to eq(:validation_error)
      expect(failed.failure.error).to include("remaining depreciable basis")
      expect(asset.reload.accumulated_depreciation_cents).to eq(70_000)
      expect(asset.remaining_basis_cents).to eq(30_000)
    end

    it "serializes concurrent capital asset void and depreciation creation" do
      asset = CapitalAssets::CreateService.call(
        property: property,
        description: "Dryer",
        asset_class: "appliance_equipment",
        placed_in_service_on: Date.new(2025, 1, 15),
        cost_cents: 100_000
      ).value!.data[:capital_asset]

      in_first_tx = Queue.new
      allow(Accounting::ReverseEntryService).to receive(:call).and_wrap_original do |original, **kwargs|
        if Thread.current[:hold_before_reverse]
          in_first_tx.push(true)
          sleep 0.15
        end
        original.call(**kwargs)
      end

      void_res = nil
      dep_res = nil

      t1 = Thread.new do
        Thread.current[:hold_before_reverse] = true
        ActiveRecord::Base.connection_pool.with_connection do
          void_res = CapitalAssets::VoidService.call(capital_asset: CapitalAsset.find(asset.id))
        end
      end

      t2 = Thread.new do
        in_first_tx.pop
        ActiveRecord::Base.connection_pool.with_connection do
          dep_res = DepreciationEntries::CreateService.call(
            capital_asset: CapitalAsset.find(asset.id),
            tax_year: 2025,
            amount_cents: 20_000
          )
        end
      end

      [ t1, t2 ].each(&:join)

      expect(void_res).to be_success
      expect(dep_res).to be_failure
      expect(dep_res.failure.code).to eq(:validation_error)
      expect(asset.reload.depreciation_entries.active.count).to eq(0)
    end
  end
end
