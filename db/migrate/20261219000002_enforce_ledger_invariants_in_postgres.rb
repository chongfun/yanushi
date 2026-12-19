class EnforceLedgerInvariantsInPostgres < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      CREATE OR REPLACE FUNCTION prevent_ledger_mutation()
      RETURNS trigger
      LANGUAGE plpgsql
      AS $$
      BEGIN
        RAISE EXCEPTION 'Ledger table % is immutable (% not allowed)', TG_TABLE_NAME, TG_OP;
      END;
      $$;

      CREATE TRIGGER trg_journal_entries_immutable
      BEFORE UPDATE OR DELETE ON journal_entries
      FOR EACH ROW EXECUTE FUNCTION prevent_ledger_mutation();

      CREATE TRIGGER trg_postings_immutable
      BEFORE UPDATE OR DELETE ON postings
      FOR EACH ROW EXECUTE FUNCTION prevent_ledger_mutation();

      CREATE OR REPLACE FUNCTION check_journal_entry_balanced()
      RETURNS trigger
      LANGUAGE plpgsql
      AS $$
      DECLARE
        target_entry_id bigint;
        posting_count integer;
        posting_sum bigint;
      BEGIN
        IF TG_TABLE_NAME = 'journal_entries' THEN
          target_entry_id := NEW.id;
        ELSE
          target_entry_id := NEW.journal_entry_id;
        END IF;

        SELECT COUNT(*), COALESCE(SUM(amount_cents), 0)
        INTO posting_count, posting_sum
        FROM postings
        WHERE journal_entry_id = target_entry_id;

        IF posting_count < 2 THEN
          RAISE EXCEPTION 'JournalEntry % must have at least 2 postings (found %)', target_entry_id, posting_count;
        END IF;

        IF posting_sum <> 0 THEN
          RAISE EXCEPTION 'JournalEntry % postings must balance to 0 (sum was %)', target_entry_id, posting_sum;
        END IF;

        RETURN NULL;
      END;
      $$;

      CREATE CONSTRAINT TRIGGER trg_journal_entries_balanced
      AFTER INSERT ON journal_entries
      DEFERRABLE INITIALLY DEFERRED
      FOR EACH ROW EXECUTE FUNCTION check_journal_entry_balanced();

      CREATE CONSTRAINT TRIGGER trg_postings_balanced
      AFTER INSERT ON postings
      DEFERRABLE INITIALLY DEFERRED
      FOR EACH ROW EXECUTE FUNCTION check_journal_entry_balanced();
    SQL
  end

  def down
    execute <<~SQL
      DROP TRIGGER IF EXISTS trg_postings_balanced ON postings;
      DROP TRIGGER IF EXISTS trg_journal_entries_balanced ON journal_entries;
      DROP FUNCTION IF EXISTS check_journal_entry_balanced();

      DROP TRIGGER IF EXISTS trg_postings_immutable ON postings;
      DROP TRIGGER IF EXISTS trg_journal_entries_immutable ON journal_entries;
      DROP FUNCTION IF EXISTS prevent_ledger_mutation();
    SQL
  end
end
