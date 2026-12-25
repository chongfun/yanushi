class AddTenantFacingDetailsToEntities < ActiveRecord::Migration[8.1]
  def change
    add_column :entities, :tenant_facing_name, :string
    add_column :entities, :mailing_address, :string
    add_column :entities, :phone_number, :string
    add_column :entities, :email_address, :string
  end
end
