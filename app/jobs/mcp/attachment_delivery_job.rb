class Mcp::AttachmentDeliveryJob < ApplicationJob
  queue_as :webhooks

  discard_on ActiveJob::DeserializationError

  def perform(card, attachment_id, creator_id, occurred_at)
    Mcp::Events.attachment_added(card:, attachment_id:, creator_id:, occurred_at:)
  end
end
