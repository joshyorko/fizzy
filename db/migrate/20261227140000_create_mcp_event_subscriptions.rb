class CreateMcpEventSubscriptions < ActiveRecord::Migration[8.2]
  def change
    create_table :mcp_event_subscriptions, id: :uuid do |t|
      t.uuid :account_id, null: false
      t.uuid :identity_id, null: false
      t.uuid :access_token_id, null: false
      t.datetime :activated_at, null: false
      t.uuid :board_id
      t.uuid :card_id
      t.uuid :user_id
      t.string :subscription_id, null: false
      t.string :name, null: false
      t.json :arguments, null: false
      t.text :delivery_url_payload, null: false
      t.text :secrets_payload, null: false
      t.datetime :expires_at
      t.datetime :unsubscribed_at
      t.timestamps
    end

    add_index :mcp_event_subscriptions, :subscription_id, unique: true
    add_index :mcp_event_subscriptions, [ :account_id, :name, :expires_at ], name: "index_mcp_event_subscriptions_for_delivery"
    add_index :mcp_event_subscriptions, [ :identity_id, :access_token_id ]
    add_index :mcp_event_subscriptions, :board_id
  end
end
