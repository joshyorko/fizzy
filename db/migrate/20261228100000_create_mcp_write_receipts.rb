class CreateMcpWriteReceipts < ActiveRecord::Migration[8.2]
  def change
    create_table :mcp_write_receipts, id: :uuid do |t|
      t.references :actor, type: :uuid, null: false, foreign_key: { to_table: :users, on_delete: :cascade }, index: false
      t.references :account, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.string :method_name, null: false
      t.string :key_digest, limit: 64, null: false
      t.string :payload_digest, limit: 64, null: false
      t.uuid :resource_id
      t.timestamps
    end

    add_index :mcp_write_receipts, [ :actor_id, :account_id, :method_name, :key_digest ], unique: true,
      name: "index_mcp_write_receipts_on_scope_and_key"
  end
end
