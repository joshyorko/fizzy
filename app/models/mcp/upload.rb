class Mcp::Upload
  MAX_BYTES = 10.megabytes
  MAX_ENCODED_BYTES = 4 * ((MAX_BYTES + 2) / 3)
  FILE_FIELDS = %w[ download_url file_id mime_type file_name ].freeze

  def initialize(arguments)
    @arguments = arguments
  end

  def create(board, user)
    validate_source
    filename = field("filename") || @file&.dig("file_name") || "attachment"
    content_type = field("content_type") || @file&.dig("mime_type")
    caption = field("caption")
    digest = field("sha256")
    invalid "Invalid filename" if filename.bytesize > 255 || filename.match?(%r{[[:cntrl:]/\\]})
    invalid "Invalid content type" if content_type && !content_type.match?(%r{\A[\w.+-]+/[\w.+-]+\z})
    invalid "Invalid SHA-256" if digest && !digest.match?(/\A\h{64}\z/)

    bytes = @file ? Mcp::FileDownload.new(@file["download_url"], limit: MAX_BYTES).read : decode
    invalid "File must be between 1 byte and 10 MB" unless bytes.bytesize.between?(1, MAX_BYTES)
    invalid "SHA-256 mismatch" if digest && !Digest::SHA256.hexdigest(bytes).casecmp?(digest)

    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(bytes), filename: filename, content_type: content_type,
      metadata: { mcp_board_id: board.id, mcp_user_id: user.id })

    {
      filename: blob.filename.to_s, content_type: blob.content_type, byte_size: blob.byte_size,
      signed_id: blob.signed_id, attachable_sgid: blob.attachable_sgid,
      embed: ActionText::Attachment.from_attachable(blob, caption: caption).to_html
    }
  end

  private
    def validate_source
      unless @arguments.key?("file") ^ @arguments.key?("content_base64")
        invalid "Provide exactly one of file or content_base64"
      end

      if @arguments.key?("file")
        @file = @arguments["file"]
        unless @file.is_a?(Hash) && (@file.keys - FILE_FIELDS).empty? &&
            @file.values.all? { it.is_a?(String) && it.present? } && @file["download_url"] && @file["file_id"]
          invalid "Invalid file object"
        end
      end
    end

    def field(key)
      if @arguments.key?(key)
        value = @arguments[key]
        invalid "Invalid #{key}" unless value.is_a?(String) && value.present?
        value
      end
    end

    def decode
      encoded = field("content_base64")
      invalid "File exceeds 10 MB" if encoded.bytesize > MAX_ENCODED_BYTES
      Base64.strict_decode64(encoded)
    rescue ArgumentError
      invalid "Invalid base64"
    end

    def invalid(message)
      raise Mcp::Toolbox::Error.new(message, code: -32602)
    end
end
