# Each step is skipped when it's already done, so a run that stopped partway
# (MySQL commits each DDL statement on its own) can simply be run again.
# Also reconciles pre-existing self-hosted oauth_clients tables so subsequent
# upstream OAuth migrations can run cleanly against existing databases.
class AddOauth < ActiveRecord::Migration[8.2]
  class Client < ActiveRecord::Base
    self.table_name = "oauth_clients"
  end

  def change
    if table_exists?(:oauth_clients)
      add_column :oauth_clients, :name, :string, null: false, default: "", if_not_exists: true
      add_column :oauth_clients, :scopes, :json, if_not_exists: true
      add_column :oauth_clients, :trusted, :boolean, default: false, if_not_exists: true
      add_column :oauth_clients, :dynamically_registered, :boolean, default: false, if_not_exists: true

      reversible do |dir|
        dir.up do
          Client.reset_column_information

          Client.find_each do |client|
            updates = {}

            if client.name.blank?
              legacy_name = client.respond_to?(:client_name) ? client.client_name : nil
              updates[:name] = legacy_name.presence || client.client_id
            end

            if client.scopes.nil?
              legacy_scope = client.respond_to?(:scope) ? client.scope : nil
              updates[:scopes] = legacy_scope.to_s.split.presence || %w[ read write ]
            end

            if client.respond_to?(:client_name) && !client.dynamically_registered? && client.client_id != "fizzy-personal-access"
              updates[:dynamically_registered] = true
            end

            client.update_columns(updates) if updates.any?
          end
        end
      end

      change_column_default :oauth_clients, :name, from: "", to: nil
    else
      create_table :oauth_clients, id: :uuid do |t|
        t.string :client_id, null: false
        t.string :name, null: false
        t.json :redirect_uris
        t.json :scopes
        t.boolean :trusted, default: false
        t.boolean :dynamically_registered, default: false

        t.timestamps

        t.index :client_id, unique: true
      end
    end

    add_reference :identity_access_tokens, :oauth_client, type: :uuid, foreign_key: false, if_not_exists: true
  end
end
