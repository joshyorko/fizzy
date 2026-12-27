module Mcp::Toolbox::Attachments
  def attachment_create(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      Mcp::Upload.new(arguments).create(board, user)
    end
  end

  private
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
