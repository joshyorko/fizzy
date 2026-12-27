class CreateMcpConfirmations < ActiveRecord::Migration[8.2]
  def change
    create_table :mcp_confirmations, id: :uuid do |t|
      t.uuid :access_token_id, null: false
      t.uuid :identity_id, null: false
      t.string :account_key, null: false
      t.string :tool_name, null: false
      t.string :arguments_digest, limit: 64, null: false
      t.datetime :expires_at, null: false
      t.datetime :consumed_at

      t.timestamps
    end

    add_index :mcp_confirmations, :expires_at
  end
end
