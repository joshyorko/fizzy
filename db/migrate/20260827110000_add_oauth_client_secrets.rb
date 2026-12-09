class AddOauthClientSecrets < ActiveRecord::Migration[8.2]
  def change
    add_column :oauth_clients, :client_secret, :string, if_not_exists: true
    add_column :oauth_clients, :token_endpoint_auth_method, :string, null: false, default: "none", if_not_exists: true
  end
end
