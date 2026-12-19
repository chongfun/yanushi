class IntroduceEntitiesAndMemberships < ActiveRecord::Migration[8.1]
  OWNED_TABLES = %i[
    accounts
    imported_transactions
    journal_entries
    parties
    properties
    receipts
    source_documents
  ].freeze

  def up
    create_table :entities do |t|
      t.string :name, null: false
      t.string :entity_type, null: false, default: "individual"
      t.string :timezone, null: false, default: "UTC"
      t.bigint :inbox_revision, null: false, default: 0
      t.timestamps
    end

    add_check_constraint :entities,
      "entity_type::text = ANY (ARRAY['individual'::character varying::text, 'llc'::character varying::text, 'partnership'::character varying::text, 'trust'::character varying::text, 'corporation'::character varying::text, 'other'::character varying::text])",
      name: "check_entities_entity_type"

    create_table :memberships do |t|
      t.references :user, null: false, foreign_key: true, type: :bigint
      t.references :entity, null: false, foreign_key: true, type: :bigint
      t.string :role, null: false, default: "owner"
      t.timestamps
    end

    add_index :memberships, %i[user_id entity_id], unique: true, name: "index_memberships_on_user_id_and_entity_id"
    add_check_constraint :memberships,
      "role::text = ANY (ARRAY['owner'::character varying::text, 'manager'::character varying::text, 'accountant_read_only'::character varying::text])",
      name: "check_memberships_role"

    add_reference :sessions, :current_entity, type: :bigint, foreign_key: { to_table: :entities, on_delete: :nullify }

    OWNED_TABLES.each do |table|
      add_column table, :entity_id, :bigint
    end

    backfill_entities_from_users!

    remove_old_user_columns!
    remove_column :users, :inbox_revision, :bigint

    OWNED_TABLES.each do |table|
      change_column_null table, :entity_id, false
      add_foreign_key table, :entities
      add_index table, :entity_id unless table == :accounts || table == :journal_entries
    end

    add_index :accounts, :entity_id
    add_index :accounts, %i[entity_id key], unique: true, name: "index_accounts_on_entity_id_and_key"

    add_index :journal_entries, :entity_id
    add_index :journal_entries, %i[entity_id occurred_on id], name: "index_journal_entries_on_entity_id_and_occurred_on_and_id"
    add_index :journal_entries, %i[entity_id source_type source_id event_type], unique: true, name: "idx_journal_entries_source_event"

    add_index :receipts, %i[entity_id payment_method external_reference],
              unique: true,
              where: "((external_reference IS NOT NULL) AND (voided_at IS NULL))",
              name: "index_receipts_on_entity_method_external_ref_active"

    add_index :source_documents, %i[entity_id attachment_sha256],
              unique: true,
              name: "idx_source_documents_entity_id_sha256"

    add_index :imported_transactions, %i[entity_id source payment_method external_reference],
              unique: true,
              where: "((payment_method IS NOT NULL) AND (external_reference IS NOT NULL))",
              name: "idx_imported_txns_entity_src_method_ext_ref"
  end

  def down
    add_column :users, :inbox_revision, :bigint, default: 0, null: false

    OWNED_TABLES.each do |table|
      add_column table, :user_id, :bigint
    end

    backfill_users_from_entities!

    remove_index :accounts, name: "index_accounts_on_entity_id_and_key"
    remove_index :accounts, column: :entity_id
    remove_index :journal_entries, name: "idx_journal_entries_source_event"
    remove_index :journal_entries, name: "index_journal_entries_on_entity_id_and_occurred_on_and_id"
    remove_index :journal_entries, column: :entity_id
    remove_index :receipts, name: "index_receipts_on_entity_method_external_ref_active"
    remove_index :receipts, column: :entity_id
    remove_index :source_documents, name: "idx_source_documents_entity_id_sha256"
    remove_index :source_documents, column: :entity_id
    remove_index :imported_transactions, name: "idx_imported_txns_entity_src_method_ext_ref"
    remove_index :imported_transactions, column: :entity_id
    remove_index :parties, column: :entity_id
    remove_index :properties, column: :entity_id

    OWNED_TABLES.each do |table|
      change_column_null table, :user_id, false
      add_foreign_key table, :users
      remove_foreign_key table, :entities
      remove_column table, :entity_id, :bigint
    end

    add_index :accounts, :user_id
    add_index :accounts, %i[user_id key], unique: true, name: "index_accounts_on_user_id_and_key"
    add_index :journal_entries, :user_id
    add_index :journal_entries, %i[user_id occurred_on id], name: "index_journal_entries_on_user_id_and_occurred_on_and_id"
    add_index :journal_entries, %i[user_id source_type source_id event_type], unique: true, name: "idx_journal_entries_source_event"
    add_index :receipts, :user_id
    add_index :receipts, %i[user_id payment_method external_reference],
              unique: true,
              where: "((external_reference IS NOT NULL) AND (voided_at IS NULL))",
              name: "index_receipts_on_user_method_external_ref_active"
    add_index :source_documents, :user_id
    add_index :source_documents, %i[user_id attachment_sha256],
              unique: true,
              name: "idx_source_documents_user_id_sha256"
    add_index :imported_transactions, :user_id
    add_index :imported_transactions, %i[user_id source payment_method external_reference],
              unique: true,
              where: "((payment_method IS NOT NULL) AND (external_reference IS NOT NULL))",
              name: "idx_imported_txns_user_src_method_ext_ref"
    add_index :parties, :user_id
    add_index :properties, :user_id

    remove_reference :sessions, :current_entity, foreign_key: { to_table: :entities }
    drop_table :memberships
    drop_table :entities
  end

  private

    def backfill_entities_from_users!
      conn = connection
      users = conn.select_all("SELECT id, timezone, inbox_revision FROM users ORDER BY id")

      users.each do |u|
        user_id = Integer(u["id"])
        tz = conn.quote(u["timezone"].presence || "UTC")
        rev = Integer(u["inbox_revision"] || 0)

        entity_id = conn.select_value(<<~SQL.squish)
          INSERT INTO entities (name, entity_type, timezone, inbox_revision, created_at, updated_at)
          VALUES ('Personal', 'individual', #{tz}, #{rev}, NOW(), NOW())
          RETURNING id
        SQL

        conn.execute(<<~SQL.squish)
          INSERT INTO memberships (user_id, entity_id, role, created_at, updated_at)
          VALUES (#{user_id}, #{Integer(entity_id)}, 'owner', NOW(), NOW())
        SQL

        conn.execute(<<~SQL.squish)
          UPDATE sessions
          SET current_entity_id = #{Integer(entity_id)}
          WHERE user_id = #{user_id} AND current_entity_id IS NULL
        SQL

        OWNED_TABLES.each do |table|
          conn.execute(<<~SQL.squish)
            UPDATE #{conn.quote_table_name(table)}
            SET entity_id = #{Integer(entity_id)}
            WHERE user_id = #{user_id}
          SQL
        end
      end
    end

    def backfill_users_from_entities!
      conn = connection
      conn.execute(<<~SQL.squish)
        UPDATE users
        SET inbox_revision = COALESCE(
          (
            SELECT e.inbox_revision
            FROM memberships m
            JOIN entities e ON e.id = m.entity_id
            WHERE m.user_id = users.id
            ORDER BY CASE m.role WHEN 'owner' THEN 0 ELSE 1 END, m.id ASC
            LIMIT 1
          ),
          0
        )
      SQL

      OWNED_TABLES.each do |table|
        qtable = conn.quote_table_name(table)
        conn.execute(<<~SQL.squish)
          UPDATE #{qtable}
          SET user_id = (
            SELECT m.user_id
            FROM memberships m
            WHERE m.entity_id = #{qtable}.entity_id
            ORDER BY CASE m.role WHEN 'owner' THEN 0 ELSE 1 END, m.id ASC
            LIMIT 1
          )
        SQL
      end
    end

    def remove_old_user_columns!
      remove_index :accounts, name: "index_accounts_on_user_id_and_key"
      remove_index :accounts, column: :user_id

      remove_index :journal_entries, name: "idx_journal_entries_source_event"
      remove_index :journal_entries, name: "index_journal_entries_on_user_id_and_occurred_on_and_id"
      remove_index :journal_entries, column: :user_id

      remove_index :receipts, name: "index_receipts_on_user_method_external_ref_active"
      remove_index :receipts, column: :user_id

      remove_index :source_documents, name: "idx_source_documents_user_id_sha256"
      remove_index :source_documents, column: :user_id

      remove_index :imported_transactions, name: "idx_imported_txns_user_src_method_ext_ref"
      remove_index :imported_transactions, column: :user_id

      remove_index :parties, column: :user_id
      remove_index :properties, column: :user_id

      OWNED_TABLES.each do |table|
        remove_foreign_key table, :users
        remove_column table, :user_id, :bigint
      end
    end
end
