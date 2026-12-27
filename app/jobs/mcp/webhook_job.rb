class Mcp::WebhookJob < ApplicationJob
  queue_as :webhooks

  class TransientFailure < StandardError; end

  retry_on TransientFailure, wait: ->(attempt) { 2**attempt }, attempts: 5 do
    Rails.logger.warn("MCP event delivery exhausted retries")
  end

  def perform(id, event_id, name, data, occurred_at)
    return unless Mcp::Events.enabled? && !Mcp::Toolbox.read_only_mode?

    subscription = Mcp::EventSubscription.active.find_by(id: id, name: name)
    return unless subscription && subscription.activated_at <= occurred_at && subscription.authorized_now?
    return unless subscription.visible_on?(data["board_id"])
    return unless subscription.account.cards.published.exists?(id: data["card_id"], board_id: data["board_id"])
    return unless subscription.delivery_url && subscription.secrets["current"]

    status = Mcp::Events.send_webhook(subscription, eventId: event_id, name: name,
      timestamp: occurred_at.utc.iso8601, data: data, cursor: nil)
    subscription.destroy! if status == 410
    raise TransientFailure if status.in?([ 408, 425, 429 ]) || status >= 500
  rescue Mcp::Events::Invalid
    Rails.logger.warn("MCP callback destination rejected")
  rescue IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse
    raise TransientFailure, "Callback unavailable", cause: nil
  end
end
