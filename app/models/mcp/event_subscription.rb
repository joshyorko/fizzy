require "json"

class Mcp::EventSubscription < ApplicationRecord
  self.table_name = "mcp_event_subscriptions"

  class << self
    def encryptor
      @encryptor ||= ActiveSupport::MessageEncryptor.new(Rails.application.key_generator.generate_key("mcp_event_subscription", 32))
    end
  end

  belongs_to :account
  belongs_to :identity
  belongs_to :board, optional: true

  scope :active, -> { where(unsubscribed_at: nil).where("expires_at IS NULL OR expires_at > ?", Time.current) }

  def delivery_url
    self.class.encryptor.decrypt_and_verify(delivery_url_payload, purpose: :mcp_event_url)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    nil
  end

  def delivery_url=(value)
    self.delivery_url_payload = self.class.encryptor.encrypt_and_sign(value, purpose: :mcp_event_url)
  end

  def secrets
    JSON.parse(self.class.encryptor.decrypt_and_verify(secrets_payload, purpose: :mcp_event_secret))
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, JSON::ParserError, TypeError
    {}
  end

  def secrets=(value)
    self.secrets_payload = self.class.encryptor.encrypt_and_sign(value.to_json, purpose: :mcp_event_secret)
  end

  def signing_secret
    secrets.fetch("current")
  end

  def authorized_now?
    token = identity&.access_tokens&.active&.find_by(id: access_token_id)
    token && token.honored? && token.write? && !token.delegated? &&
      (!token.account_bound? || token.account_id == account_id) && Account.active.exists?(account_id)
  end

  def visible_on?(event_board_id)
    identity.users.active.where(account_id: account_id).joins(:accesses).where(accesses: { board_id: event_board_id }).exists?
  end
end
