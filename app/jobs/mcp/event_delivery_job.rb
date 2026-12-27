class Mcp::EventDeliveryJob < ApplicationJob
  queue_as :webhooks

  discard_on ActiveJob::DeserializationError

  def perform(event)
    Mcp::Events.deliver(event)
  end
end
