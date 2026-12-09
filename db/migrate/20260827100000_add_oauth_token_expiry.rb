class AddOauthTokenExpiry < ActiveRecord::Migration[8.2]
  def change
    add_column :identity_access_tokens, :refresh_token, :string, if_not_exists: true
    add_column :identity_access_tokens, :expires_at, :datetime, if_not_exists: true
    add_index :identity_access_tokens, :refresh_token, unique: true, if_not_exists: true
  end
end
