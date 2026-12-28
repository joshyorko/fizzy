class CreateMcpReviews < ActiveRecord::Migration[8.2]
  def change
    create_table :mcp_review_subscriptions, id: :uuid do |t|
      t.references :account, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :board, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :access_token, type: :uuid, null: false, foreign_key: { to_table: :identity_access_tokens, on_delete: :cascade }
      t.json :columns, null: false
      t.datetime :activated_at, null: false
      t.uuid :activation_event_id
      t.datetime :disabled_at
      t.timestamps
    end
    add_index :mcp_review_subscriptions, [ :access_token_id, :board_id ], unique: true, name: "index_mcp_review_subscriptions_on_grant_and_board"

    create_table :mcp_review_items, id: :uuid do |t|
      t.references :review_subscription, type: :uuid, null: false, foreign_key: { to_table: :mcp_review_subscriptions, on_delete: :cascade }
      t.references :event, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :card, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :column, type: :uuid, foreign_key: { on_delete: :nullify }
      t.datetime :occurred_at, null: false
      t.datetime :superseded_at
      t.references :reviewed_by, type: :uuid, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :reviewed_at
      t.string :action
      t.text :outcome
      t.text :blocker
      t.timestamps
    end
    add_index :mcp_review_items, [ :review_subscription_id, :event_id ], unique: true, name: "index_mcp_review_items_on_subscription_and_event"
    add_index :mcp_review_items, [ :review_subscription_id, :card_id, :occurred_at ], name: "index_mcp_review_items_on_subscription_and_card"
    add_index :mcp_review_items, [ :review_subscription_id, :card_id, :superseded_at, :reviewed_at ], name: "index_mcp_review_items_on_subscription_card_state"
  end
end
