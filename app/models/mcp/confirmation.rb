class Mcp::Confirmation < ApplicationRecord
  self.table_name = "mcp_confirmations"

  LIFETIME = 5.minutes

  class Invalid < StandardError; end

  class << self
    def issue!(access_token:, account_id:, name:, arguments:)
      where("expires_at <= ?", Time.current).delete_all
      expires_at = LIFETIME.from_now
      confirmation = create!(
        access_token_id: access_token.id,
        identity_id: access_token.identity_id,
        account_key: account_id.to_s,
        tool_name: name,
        arguments_digest: arguments_digest(arguments),
        expires_at: expires_at
      )
      verifier.generate({
        "id" => confirmation.id,
        "access_token_id" => access_token.id,
        "identity_id" => access_token.identity_id,
        "account_key" => account_id.to_s,
        "tool_name" => name,
        "arguments_digest" => confirmation.arguments_digest
      }, purpose: :mcp_confirmation, expires_at: expires_at)
    end

    def consume!(signed_state, access_token:, account_id:, name:, arguments:, input_responses:)
      raise Invalid unless signed_state.is_a?(String) && signed_state.bytesize <= 4096

      claims = verifier.verify(signed_state, purpose: :mcp_confirmation)
      raise Invalid unless claims.is_a?(Hash)
      claims = claims.stringify_keys
      expected = {
        "access_token_id" => access_token.id,
        "identity_id" => access_token.identity_id,
        "account_key" => account_id.to_s,
        "tool_name" => name,
        "arguments_digest" => arguments_digest(arguments)
      }
      raise Invalid unless expected.all? { |key, value| claims[key] == value }

      action = confirmation_action(input_responses)
      raise Invalid unless action

      now = Time.current
      consumed = where(id: claims.fetch("id"), access_token_id: access_token.id, identity_id: access_token.identity_id)
        .where(account_key: account_id.to_s, tool_name: name, arguments_digest: expected.fetch("arguments_digest"))
        .where(consumed_at: nil).where("expires_at > ?", now).update_all(consumed_at: now)
      raise Invalid unless consumed == 1

      action == :accept
    rescue ActiveSupport::MessageVerifier::InvalidSignature, KeyError, TypeError
      raise Invalid
    end

    private
      def verifier
        @verifier ||= ActiveSupport::MessageVerifier.new(
          Rails.application.key_generator.generate_key("mcp_confirmation"), url_safe: true
        )
      end

      def arguments_digest(arguments)
        Digest::SHA256.hexdigest(JSON.generate(canonicalize(arguments)))
      end

      def canonicalize(value)
        case value
        when Hash
          value.keys.map(&:to_s).sort.to_h do |key|
            [ key, canonicalize(value.key?(key) ? value[key] : value[key.to_sym]) ]
          end
        when Array
          value.map { |item| canonicalize(item) }
        else
          value
        end
      end

      def confirmation_action(input_responses)
        return unless input_responses.is_a?(Hash) && input_responses.keys == [ "confirmation" ]

        answer = input_responses["confirmation"]
        return unless answer.is_a?(Hash)

        case answer["action"]
        when "accept"
          :accept if answer.dig("content", "confirmed") == true
        when "decline", "cancel"
          :decline
        end
      end
  end
end
