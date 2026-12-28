class Mcp::ReviewDeliveryJob < ApplicationJob
  queue_as :webhooks

  discard_on ActiveJob::DeserializationError
  retry_on ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, wait: :polynomially_longer, attempts: 3

  def perform(event)
    Mcp::ReviewSubscription.deliver(event)
  end
end
