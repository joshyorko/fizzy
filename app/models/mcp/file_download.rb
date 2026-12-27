require "net/http"

class Mcp::FileDownload
  HOSTS = %w[ files.oaiusercontent.com files.openai.com ].freeze
  DeadlineExceeded = Class.new(StandardError)

  def initialize(url, limit:)
    @url, @limit = url, limit
  end

  def read
    uri = URI.parse(@url)
    unless uri.is_a?(URI::HTTPS) && HOSTS.include?(uri.host) && uri.port == 443 && !uri.userinfo && !uri.fragment
      invalid_download
    end

    Timeout.timeout(20, DeadlineExceeded) do
      address = Surfguard.resolve_public_ip(uri.to_s, policy: Rails.configuration.x.outbound_policy.iana_special_use)
      invalid_download if address.blank?

      connection(uri, address).start do |http|
        request = Net::HTTP::Get.new(uri, "Accept-Encoding" => "identity")
        http.request(request) { |response| return read_body(response) }
      end
    end
  rescue URI::Error, ArgumentError, Surfguard::Unresolvable, Resolv::ResolvError,
         SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError, Timeout::Error,
         DeadlineExceeded, Net::ProtocolError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError
    invalid_download
  end

  private
    def connection(uri, address)
      # Pin the admitted address while keeping the original host for TLS and SNI.
      Net::HTTP.new(uri.host, uri.port, nil).tap do |http|
        http.ipaddr = address
        http.use_ssl = true
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER
        http.open_timeout = 5
        http.read_timeout = 10
        http.max_retries = 0
      end
    end

    def read_body(response)
      invalid_download unless response.is_a?(Net::HTTPOK) && response["Content-Encoding"].to_s.downcase.in?([ "", "identity" ])
      invalid_download if response.content_length.to_i > @limit

      bytes = +"".b
      response.read_body do |chunk|
        invalid_download if bytes.bytesize + chunk.bytesize > @limit
        bytes << chunk
      end
      invalid_download if response.content_length && bytes.bytesize != response.content_length
      bytes
    end

    def invalid_download
      raise Mcp::Toolbox::Error.new("Cannot download file from a trusted HTTPS source within the size limit", code: -32602)
    end
end
