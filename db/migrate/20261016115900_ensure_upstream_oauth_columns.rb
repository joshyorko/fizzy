# Ensures legacy self-hosted databases have the upstream OAuth columns before
# CreatePersonalAccessClient runs, even if the database was originally loaded
# from a pre-merge schema at a later version than 20251231163456.
class EnsureUpstreamOauthColumns < ActiveRecord::Migration[8.2]
  class Client < ActiveRecord::Base
    self.table_name = "oauth_clients"
  end

  def up
    if table_exists?(:oauth_clients)
      unless column_exists?(:oauth_clients, :name)
        add_column :oauth_clients, :name, :string, null: false, default: ""
        backfill_name = true
      end

      add_column :oauth_clients, :scopes, :json, if_not_exists: true
      add_column :oauth_clients, :trusted, :boolean, default: false, if_not_exists: true
      add_column :oauth_clients, :dynamically_registered, :boolean, default: false, if_not_exists: true
      add_column :oauth_clients, :token_endpoint_auth_method, :string, null: false, default: "none", if_not_exists: true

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

      change_column_default :oauth_clients, :name, from: "", to: nil if backfill_name
    end

    add_reference :identity_access_tokens, :oauth_client, type: :uuid, foreign_key: false, if_not_exists: true
    add_column :identity_access_tokens, :authorization_code_jti, :string, if_not_exists: true
    add_index :identity_access_tokens, :authorization_code_jti, unique: true, if_not_exists: true
    add_column :identity_access_tokens, :refresh_token, :string, if_not_exists: true
    add_index :identity_access_tokens, :refresh_token, unique: true, if_not_exists: true
    add_column :identity_access_tokens, :expires_at, :datetime, if_not_exists: true
  end

  def down
    # No-op: reconciliation migration for pre-merge self-hosted databases.
  end
end
