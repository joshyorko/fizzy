module Mcp::Toolbox::Attachments
  def attachment_create(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      Mcp::Upload.new(arguments).create(board, user)
    end
  end

  private
    # Only expose bounded raster previews of authorized card embeds to the widget.
    # Never give the iframe storage credentials or fetch a URL from user HTML.
    def card_previews(card)
      card.description.embeds.blobs.first(3).filter_map { |blob| raster_preview(blob, card) }
    end

    def card_cover(card)
      raster_preview(card.image.blob, card) if card.image.attached?
    end

    def raster_preview(original, card)
      return unless original.account_id == card.account_id && original.image?

      blob = preview_blob(original)
      return unless blob && blob.account_id == card.account_id && previewable_raster?(blob)

      bytes = blob.download_chunk(0...blob.byte_size)
      { name: original.filename.to_s, src: "data:#{blob.content_type};base64,#{Base64.strict_encode64(bytes)}" } if bytes.bytesize == blob.byte_size
    rescue StandardError => error
      Rails.logger.warn("MCP preview unavailable (#{error.class})")
      nil
    end

    def previewable_raster?(blob)
      blob.byte_size.between?(1, 128.kilobytes) && blob.content_type.in?(%w[ image/jpeg image/png image/webp image/gif ])
    end

    def preview_blob(original)
      return original if previewable_raster?(original)
      return unless original.variable?

      digest = original.variant(::Attachments::VARIANTS.fetch(:small)).variation.digest
      original.variant_records.find_by(variation_digest: digest)&.image&.blob
    end

    # Inspect the canonical nodes, including attachments converted from Trix HTML.
    # A valid SGID identifies a record, but says nothing about board access.
    def rich_text(html, board)
      return if html.nil?

      content = ActionText::Content.new(html)
      content.attachables.each do |attachable|
        unless allowed_attachment?(attachable, board)
          raise Mcp::Toolbox::Error.new("Attachment not available on this board", code: -32602)
        end
      end
      content
    end

    def allowed_attachment?(record, board)
      case record
      when ActiveStorage::Blob
        return false unless record.account_id == board.account_id

        if record.attachments.exists?
          record.attachments.includes(:record).any? do |attachment|
            parent = attachment.record
            parent = parent.record if parent.is_a?(ActionText::RichText)
            card = parent.card if parent.is_a?(Card) || parent.is_a?(Comment)
            card && card.published? && card.board == board
          end
        else
          record.metadata["mcp_board_id"] == board.id && record.metadata["mcp_user_id"] == Current.user.id
        end
      when User
        board.users.active.exists?(record.id)
      when Card
        record.board == board && record.published?
      else
        false
      end
    end
end
