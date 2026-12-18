class AddExpirationToSessions < ActiveRecord::Migration[8.1]
  def change
    change_table :sessions, bulk: true do |t|
      t.datetime :expires_at
      t.datetime :last_active_at
    end

    add_index :sessions, :expires_at
  end
end
