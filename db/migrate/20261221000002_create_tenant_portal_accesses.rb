class CreateTenantPortalAccesses < ActiveRecord::Migration[8.1]
  def change
    unless index_exists?(:parties, %i[entity_id id], name: "idx_parties_entity_id_id")
      add_index :parties, %i[entity_id id], unique: true, name: "idx_parties_entity_id_id"
    end

    create_table :tenant_portal_accesses do |t|
      t.references :entity, null: false, foreign_key: true
      t.references :party, null: false, foreign_key: true
      t.references :user, null: true, foreign_key: true
      t.references :invited_by_user, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :invited_email, null: false
      t.string :token_digest, null: true
      t.datetime :invited_at, null: false
      t.datetime :expires_at, null: false
      t.datetime :accepted_at, null: true
      t.datetime :revoked_at, null: true
      t.timestamps
    end

    add_foreign_key :tenant_portal_accesses, :parties,
                    column: %i[entity_id party_id],
                    primary_key: %i[entity_id id],
                    name: "fk_tenant_portal_accesses_entity_party"

    add_index :tenant_portal_accesses, :party_id,
              unique: true,
              where: "revoked_at IS NULL",
              name: "idx_tenant_portal_accesses_active_party"

    add_index :tenant_portal_accesses, :token_digest,
              unique: true,
              where: "token_digest IS NOT NULL",
              name: "idx_tenant_portal_accesses_token_digest"

    add_index :tenant_portal_accesses, %i[user_id revoked_at],
              name: "idx_tenant_portal_accesses_user_revoked"

    add_check_constraint :tenant_portal_accesses,
                         "accepted_at IS NULL OR user_id IS NOT NULL",
                         name: "chk_tenant_portal_accesses_accepted_has_user"

    add_check_constraint :tenant_portal_accesses,
                         "expires_at > invited_at",
                         name: "chk_tenant_portal_accesses_expires_after_invited"

    add_check_constraint :tenant_portal_accesses,
                         "accepted_at IS NULL OR token_digest IS NULL",
                         name: "chk_tenant_portal_accesses_accepted_clears_token"

    add_check_constraint :tenant_portal_accesses,
                         "revoked_at IS NULL OR token_digest IS NULL",
                         name: "chk_tenant_portal_accesses_revoked_clears_token"
  end
end
