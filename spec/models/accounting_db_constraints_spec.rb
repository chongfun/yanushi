require "rails_helper"

RSpec.describe "Accounting Database Constraints", type: :model do
  let!(:entity) { create(:entity) }
  let(:property) { create(:property, entity: entity) }
  let(:unit) { create(:rentable_unit, property: property) }
  let(:tenancy) { create(:tenancy, rentable_unit: unit) }
  let(:party) { create(:party, entity: entity) }
  let(:cash_account) { entity.accounts.find_by!(key: "cash") }
  let(:income_account) { entity.accounts.find_by!(key: "rental_income") }

  def within_savepoint(&block)
    ActiveRecord::Base.transaction(requires_new: true, &block)
  end

  context "with a fixture journal entry" do
    let!(:journal_entry) do
      create(:journal_entry,
        entity: entity,
        source_type: "Expense",
        source_id: 999,
        event_type: "expense_posted",
        occurred_on: Date.current,
        posted_at: Time.current
      )
    end

    describe "accounts check constraint" do
      it "enforces account_type check constraint at PostgreSQL level" do
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO accounts (entity_id, key, name, account_type, active, created_at, updated_at) " \
              "VALUES (#{entity.id}, 'invalid_raw_key', 'Invalid Account', 'bogus_type', true, NOW(), NOW())"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /check_accounts_account_type/)
      end
    end

    describe "postings check constraint" do
      it "enforces amount_cents <> 0 at PostgreSQL level" do
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO postings (entity_id, journal_entry_id, account_id, amount_cents, created_at) " \
              "VALUES (#{entity.id}, #{journal_entry.id}, #{cash_account.id}, 0, NOW())"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /check_postings_amount_cents_nonzero/)
      end
    end

    describe "postings composite foreign keys" do
      let(:other_entity) { create(:entity) }
      let(:other_account) { other_entity.accounts.find_by!(key: "cash") }
      let(:other_entry) do
        create(:journal_entry,
          entity: other_entity,
          source_type: "Expense",
          source_id: 998,
          event_type: "expense_posted",
          occurred_on: Date.current,
          posted_at: Time.current
        )
      end

      it "enforces fk_postings_entity_account against cross-entity account references" do
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO postings (entity_id, journal_entry_id, account_id, amount_cents, created_at) " \
              "VALUES (#{entity.id}, #{journal_entry.id}, #{other_account.id}, 1000, NOW())"
            )
          end
        }.to raise_error(ActiveRecord::InvalidForeignKey, /fk_postings_entity_account/)
      end

      it "enforces fk_postings_entity_journal_entry against cross-entity journal entry references" do
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO postings (entity_id, journal_entry_id, account_id, amount_cents, created_at) " \
              "VALUES (#{entity.id}, #{other_entry.id}, #{cash_account.id}, 1000, NOW())"
            )
          end
        }.to raise_error(ActiveRecord::InvalidForeignKey, /fk_postings_entity_journal_entry/)
      end
    end

    describe "journal_entries check constraint" do
      it "enforces source_id > 0 at PostgreSQL level" do
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO journal_entries (entity_id, source_type, source_id, event_type, occurred_on, posted_at, created_at) " \
              "VALUES (#{entity.id}, 'Expense', 0, 'test_event', CURRENT_DATE, NOW(), NOW())"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /check_journal_entries_source_id_positive/)
      end
    end

    describe "journal_entries unique index constraints" do
      it "enforces unique source-event tuple at PostgreSQL level" do
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO journal_entries (entity_id, source_type, source_id, event_type, occurred_on, posted_at, created_at) " \
              "VALUES (#{entity.id}, 'Expense', 999, 'expense_posted', CURRENT_DATE, NOW(), NOW())"
            )
          end
        }.to raise_error(ActiveRecord::RecordNotUnique, /idx_journal_entries_source_event/)
      end

      it "enforces single reversal_of_id constraint at PostgreSQL level" do
        reversal1 = create(:journal_entry,
          entity: entity,
          source_type: "JournalEntry",
          source_id: journal_entry.id,
          event_type: "reversal",
          reversal_of: journal_entry
        )
        expect(reversal1).to be_persisted

        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO journal_entries (entity_id, source_type, source_id, event_type, occurred_on, posted_at, reversal_of_id, created_at) " \
              "VALUES (#{entity.id}, 'JournalEntry', #{journal_entry.id}, 'reversal_dup', CURRENT_DATE, NOW(), #{journal_entry.id}, NOW())"
            )
          end
        }.to raise_error(ActiveRecord::RecordNotUnique, /idx_journal_entries_single_reversal/)
      end
    end

    describe "dimension lifecycle deletion protection" do
      let!(:posting) do
        create(:posting,
          journal_entry: journal_entry,
          account: cash_account,
          amount_cents: 10_000,
          property: property,
          rentable_unit: unit,
          tenancy: tenancy,
          party: party
        )
      end

      it "prevents deleting Property when referenced by postings" do
        expect {
          property.destroy
        }.not_to change(Property, :count)
        expect(property.destroyed?).to be(false)

        prop_direct = create(:property, entity: entity)
        create(:posting, journal_entry: journal_entry, account: cash_account, property: prop_direct)
        expect {
          prop_direct.destroy
        }.not_to change(Property, :count)
        expect(prop_direct.errors[:base]).to be_present
      end

      it "prevents deleting RentableUnit when referenced by postings" do
        expect {
          unit.destroy
        }.not_to change(RentableUnit, :count)
        expect(unit.errors[:base]).to be_present
      end

      it "prevents deleting Tenancy when referenced by postings" do
        expect {
          tenancy.destroy
        }.not_to change(Tenancy, :count)
        expect(tenancy.errors[:base]).to be_present
        expect(tenancy.financial_history?).to be(true)
      end

      it "prevents deleting Party when referenced by postings" do
        expect {
          party.destroy
        }.not_to change(Party, :count)
        expect(party.errors[:base]).to be_present
      end
    end

    describe "ledger immutability triggers" do
      let!(:posting) do
        create(:posting,
          journal_entry: journal_entry,
          account: cash_account,
          amount_cents: 10_000
        )
      end

      it "blocks updates to journal_entries via update_columns or raw SQL" do
        expect {
          within_savepoint { journal_entry.update_columns(event_type: "tampered") }
        }.to raise_error(ActiveRecord::StatementInvalid, /Ledger table journal_entries is immutable/)

        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "UPDATE journal_entries SET occurred_on = DATE '2020-01-01' WHERE id = #{journal_entry.id}"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /Ledger table journal_entries is immutable/)
      end

      it "blocks deletes from journal_entries via delete_all or raw SQL" do
        expect {
          within_savepoint { JournalEntry.where(id: journal_entry.id).delete_all }
        }.to raise_error(ActiveRecord::StatementInvalid, /Ledger table journal_entries is immutable/)

        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute("DELETE FROM journal_entries WHERE id = #{journal_entry.id}")
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /Ledger table journal_entries is immutable/)
      end

      it "blocks updates to postings via update_columns or raw SQL" do
        expect {
          within_savepoint { posting.update_columns(amount_cents: 50_000) }
        }.to raise_error(ActiveRecord::StatementInvalid, /Ledger table postings is immutable/)

        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute("UPDATE postings SET memo = 'tampered' WHERE id = #{posting.id}")
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /Ledger table postings is immutable/)
      end

      it "blocks deletes from postings via delete_all or raw SQL" do
        expect {
          within_savepoint { Posting.where(id: posting.id).delete_all }
        }.to raise_error(ActiveRecord::StatementInvalid, /Ledger table postings is immutable/)

        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute("DELETE FROM postings WHERE id = #{posting.id}")
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /Ledger table postings is immutable/)
      end
    end
  end

  describe "deferred zero-sum balance constraint triggers" do
    def enforce_constraints_in_savepoint!(&block)
      within_savepoint do
        yield
        ActiveRecord::Base.connection.execute("SET CONSTRAINTS ALL IMMEDIATE")
      end
    ensure
      ActiveRecord::Base.connection.execute("SET CONSTRAINTS ALL DEFERRED")
    end

    it "rejects committing a journal entry with 0 postings" do
      expect {
        enforce_constraints_in_savepoint! do
          create(:journal_entry, entity: entity, source_type: "Expense", source_id: 700, event_type: "empty_entry")
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /must have at least 2 postings/)
    end

    it "rejects committing a journal entry with only 1 posting" do
      expect {
        enforce_constraints_in_savepoint! do
          entry = create(:journal_entry, entity: entity, source_type: "Expense", source_id: 701, event_type: "single_posting")
          create(:posting, journal_entry: entry, account: cash_account, amount_cents: 10_000)
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /must have at least 2 postings/)
    end

    it "rejects committing a journal entry whose postings do not sum to zero" do
      expect {
        enforce_constraints_in_savepoint! do
          entry = create(:journal_entry, entity: entity, source_type: "Expense", source_id: 702, event_type: "unbalanced")
          create(:posting, journal_entry: entry, account: cash_account, amount_cents: 10_000)
          create(:posting, journal_entry: entry, account: income_account, amount_cents: -9_900)
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /must balance to 0/)
    end

    it "rejects adding an unbalanced third posting to an existing balanced journal entry" do
      entry = create(:journal_entry, entity: entity, source_type: "Expense", source_id: 703, event_type: "balanced_then_tampered")
      create(:posting, journal_entry: entry, account: cash_account, amount_cents: 10_000)
      create(:posting, journal_entry: entry, account: income_account, amount_cents: -10_000)

      expect {
        enforce_constraints_in_savepoint! do
          ActiveRecord::Base.connection.execute(
            "INSERT INTO postings (entity_id, journal_entry_id, account_id, amount_cents, created_at) " \
            "VALUES (#{entity.id}, #{entry.id}, #{cash_account.id}, 500, NOW())"
          )
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /must balance to 0/)
    end

    it "allows committing a balanced journal entry with two or more postings" do
      expect {
        enforce_constraints_in_savepoint! do
          entry = create(:journal_entry, entity: entity, source_type: "Expense", source_id: 704, event_type: "valid_balanced")
          create(:posting, journal_entry: entry, account: cash_account, amount_cents: 10_000)
          create(:posting, journal_entry: entry, account: income_account, amount_cents: -10_000)
        end
      }.not_to raise_error
    end
  end

  describe "temporal exclusion and date-order constraints" do
    describe "tenancies" do
      it "rejects inverted commencement and termination dates via check_tenancies_date_order" do
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO tenancies (rentable_unit_id, agreement_type, commencement_date, termination_date, created_at, updated_at) " \
              "VALUES (#{unit.id}, 'fixed_term', DATE '2026-06-01', DATE '2026-05-01', NOW(), NOW())"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /check_tenancies_date_order/)
      end

      it "rejects overlapping tenancies on the same unit even when bypassing validations" do
        ActiveRecord::Base.connection.execute(
          "INSERT INTO tenancies (rentable_unit_id, agreement_type, commencement_date, termination_date, created_at, updated_at) " \
          "VALUES (#{unit.id}, 'fixed_term', DATE '2026-01-01', DATE '2026-12-31', NOW(), NOW())"
        )

        # Boundary-touching end == start overlaps under inclusive [] daterange
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO tenancies (rentable_unit_id, agreement_type, commencement_date, termination_date, created_at, updated_at) " \
              "VALUES (#{unit.id}, 'fixed_term', DATE '2026-12-31', DATE '2027-06-30', NOW(), NOW())"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /excl_tenancies_non_overlapping_dates/)

        # Adjacent next-day tenancy succeeds
        expect {
          ActiveRecord::Base.connection.execute(
            "INSERT INTO tenancies (rentable_unit_id, agreement_type, commencement_date, termination_date, created_at, updated_at) " \
            "VALUES (#{unit.id}, 'month_to_month', DATE '2027-01-01', NULL, NOW(), NOW())"
          )
        }.not_to raise_error

        # Overlap against open-ended NULL termination_date is rejected
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO tenancies (rentable_unit_id, agreement_type, commencement_date, termination_date, created_at, updated_at) " \
              "VALUES (#{unit.id}, 'fixed_term', DATE '2028-01-01', DATE '2028-06-30', NOW(), NOW())"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /excl_tenancies_non_overlapping_dates/)
      end
    end

    describe "rent_terms" do
      let!(:bounded_tenancy) do
        create(:tenancy,
          rentable_unit: unit,
          agreement_type: "month_to_month",
          commencement_date: Date.new(2025, 1, 1),
          termination_date: nil
        )
      end

      it "rejects inverted effective_from and effective_until dates via check_rent_terms_date_order" do
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO rent_terms (tenancy_id, amount_cents, frequency, due_day, effective_from, effective_until, created_at, updated_at) " \
              "VALUES (#{bounded_tenancy.id}, 150000, 'monthly', 1, DATE '2026-06-01', DATE '2026-05-01', NOW(), NOW())"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /check_rent_terms_date_order/)
      end

      it "rejects overlapping rent terms on the same tenancy even when bypassing validations" do
        ActiveRecord::Base.connection.execute(
          "INSERT INTO rent_terms (tenancy_id, amount_cents, frequency, due_day, effective_from, effective_until, created_at, updated_at) " \
          "VALUES (#{bounded_tenancy.id}, 150000, 'monthly', 1, DATE '2025-01-01', DATE '2025-12-31', NOW(), NOW())"
        )

        # Overlapping bounded range
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO rent_terms (tenancy_id, amount_cents, frequency, due_day, effective_from, effective_until, created_at, updated_at) " \
              "VALUES (#{bounded_tenancy.id}, 160000, 'monthly', 1, DATE '2025-12-31', DATE '2026-06-30', NOW(), NOW())"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /excl_rent_terms_non_overlapping_dates/)

        # Adjacent next-day open-ended term succeeds
        expect {
          ActiveRecord::Base.connection.execute(
            "INSERT INTO rent_terms (tenancy_id, amount_cents, frequency, due_day, effective_from, effective_until, created_at, updated_at) " \
            "VALUES (#{bounded_tenancy.id}, 160000, 'monthly', 1, DATE '2026-01-01', NULL, NOW(), NOW())"
          )
        }.not_to raise_error

        # Overlap against open-ended term is rejected
        expect {
          within_savepoint do
            ActiveRecord::Base.connection.execute(
              "INSERT INTO rent_terms (tenancy_id, amount_cents, frequency, due_day, effective_from, effective_until, created_at, updated_at) " \
              "VALUES (#{bounded_tenancy.id}, 170000, 'monthly', 1, DATE '2027-01-01', DATE '2027-12-31', NOW(), NOW())"
            )
          end
        }.to raise_error(ActiveRecord::StatementInvalid, /excl_rent_terms_non_overlapping_dates/)
      end
    end
  end
end
