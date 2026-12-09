# Reconciles existing self-hosted databases that ran the pre-upstream OAuth
# migrations (20260501000001..20260514160000) with upstream's OAuth 2.1 schema.
# Fresh databases that already have the upstream schema skip every step.
class ReconcileLegacySelfHostedOauth < ActiveRecord::Migration[8.2]
  class AccessToken < ActiveRecord::Base
    self.table_name = "identity_access_tokens"
  end

  def up
    if column_exists?(:identity_access_tokens, :revoked_at)
      AccessToken.where.not(revoked_at: nil).delete_all
    end

    if column_exists?(:identity_access_tokens, :resource) && column_exists?(:identity_access_tokens, :audience)
      AccessToken.where(audience: nil).where.not(resource: nil).update_all("audience = resource")
    end

    if foreign_key_exists?(:identity_access_tokens, :oauth_clients)
      remove_foreign_key :identity_access_tokens, :oauth_clients
    end

    remove_index :identity_access_tokens, :resource, if_exists: true
    remove_index :identity_access_tokens, :revoked_at, if_exists: true
    remove_index :identity_access_tokens, :expires_at, if_exists: true

    remove_column :identity_access_tokens, :resource, if_exists: true
    remove_column :identity_access_tokens, :revoked_at, if_exists: true
    remove_column :identity_access_tokens, :last_used_at, if_exists: true

    remove_column :oauth_clients, :client_name, if_exists: true
    remove_column :oauth_clients, :scope, if_exists: true
    remove_column :oauth_clients, :grant_types, if_exists: true
    remove_column :oauth_clients, :response_types, if_exists: true

    if table_exists?(:oauth_clients) && column_exists?(:oauth_clients, :redirect_uris)
      change_column_null :oauth_clients, :redirect_uris, true
    end

    drop_table :oauth_authorization_codes, if_exists: true
  end

  def down
    # Legacy self-hosted OAuth tables/columns were superseded by upstream OAuth 2.1.
  end
end
