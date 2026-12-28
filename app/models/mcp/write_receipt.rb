class Mcp::WriteReceipt < ApplicationRecord
  self.table_name = "mcp_write_receipts"

  class KeyMismatch < Mcp::Toolbox::Error
    def initialize
      super("idempotency_key was already used with different input", code: -32602)
    end
  end

  belongs_to :actor, class_name: "User"
  belongs_to :account

  class << self
    def record(actor:, method:, key:, arguments:, scope:)
      return yield if key.nil?

      payload = IdempotentRequest.digest(arguments.except("idempotency_key"))
      transaction do
        receipt = create_or_find_by!(
          actor: actor, account: actor.account, method_name: method, key_digest: Digest::SHA256.hexdigest(key)
        ) do |new_receipt|
          new_receipt.payload_digest = payload
        end

        if receipt.previously_new_record?
          yield.tap { |resource| receipt.update!(resource_id: resource.id) }
        elsif receipt.payload_digest == payload
          scope.find(receipt.resource_id)
        else
          raise KeyMismatch
        end
      end
    end
  end
end
