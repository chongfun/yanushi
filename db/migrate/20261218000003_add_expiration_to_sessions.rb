class AddExpirationToSessions < ActiveRecord::Migration[8.1]
  def change
    change_table :sessions, bulk: true do |t|
      t.datetime :expires_at
      t.datetime :last_active_at
    end

    reversible do |dir|
      dir.up do
        execute <<~SQL.squish
          UPDATE sessions
          SET expires_at = created_at + INTERVAL '30 days',
              last_active_at = COALESCE(updated_at, created_at)
          WHERE expires_at IS NULL OR last_active_at IS NULL
        SQL
      end
    end

    change_column_null :sessions, :expires_at, false
    change_column_null :sessions, :last_active_at, false
    add_index :sessions, :expires_at
  end
end
