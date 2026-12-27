module Mcp::Toolbox::WorkflowCatalog
  private
    def workflow_definitions
      account = { account_id: string_schema("Account id or account slug") }
      board = account.merge(board_id: string_schema("Accessible board id"))
      card = account.merge(card_id: string_schema("Card id or card number"))
      paging = { page: page_schema, limit: integer_schema("Maximum results") }

      [
        write_tool("attachment_create", "Upload attachment", "Upload up to 10 MB using either content_base64 or a ChatGPT file. Insert the returned embed in a card description or comment body on this board.", board.merge(
          filename: string_schema("Filename including extension, overrides file_name"),
          content_type: string_schema("MIME type hint, overrides mime_type"),
          content_base64: string_schema("Strict base64 file bytes"),
          file: object_schema({
            download_url: string_schema("Temporary HTTPS file URL"),
            file_id: string_schema("ChatGPT file id"),
            mime_type: string_schema("MIME type"),
            file_name: string_schema("Original filename")
          }, required: %w[ download_url file_id ]),
          caption: string_schema("Displayed caption"),
          sha256: string_schema("Expected SHA-256 hex digest of the file bytes")
        ), required: %w[ account_id board_id ]),
        read_tool("activity_list", "List activity", "List recent events on accessible boards, newest first.", account.merge(paging,
          board_id: string_schema("Board id"), creator_id: string_schema("Event creator id")
        ), required: %w[ account_id ]),
        write_tool("board_create", "Create board", "Create a private board unless account-wide access is explicitly requested.", account.merge(
          name: string_schema("Board name"), all_access: boolean_schema("Give all account members access")
        ), required: %w[ account_id name ]),
        read_tool("board_access_list", "List board access", "List active members and their involvement on a board.", board.merge(paging), required: %w[ account_id board_id ]),
        write_tool("column_create", "Create column", "Add a workflow column to an accessible board.", board.merge(
          name: string_schema("Column name"), color: column_color_schema
        ), required: %w[ account_id board_id name ]),
        write_tool("card_move_to_board", "Move card to board", "Move a card to another accessible board in this account. Clears the column and can grant assignees access to the destination.", card.merge(
          board_id: string_schema("Destination board id")
        ), required: %w[ card_id board_id ], destructive: true, idempotent: true),
        write_tool("comment_update", "Edit comment", "Replace the body of your own comment.", card.merge(
          comment_id: string_schema("Comment id"), body: rich_text_schema("Replacement comment body")
        ), required: %w[ card_id comment_id body ], destructive: true, idempotent: true),
        write_tool("card_watch", "Set card watch", "Set your notification preference for a card.", card.merge(
          watching: boolean_schema("True to watch, false to stop watching")
        ), required: %w[ card_id watching ], idempotent: true),
        write_tool("card_pin", "Set card pin", "Pin or unpin a card in your tray.", card.merge(
          pinned: boolean_schema("True to pin, false to unpin")
        ), required: %w[ card_id pinned ], idempotent: true),
        read_tool("pin_list", "List pinned cards", "List your accessible pinned cards, newest pin first.", account.merge(paging), required: %w[ account_id ]),
        read_tool("step_list", "List checklist steps", "Read the ordered checklist on a card.", card, required: %w[ card_id ])
      ]
    end

    def upload_schema
      object_schema(
        filename: string_schema("Stored filename"), content_type: string_schema("Identified MIME type"),
        byte_size: integer_schema("File size in bytes"), signed_id: string_schema("Active Storage signed id"),
        attachable_sgid: string_schema("Action Text attachable SGID"), embed: string_schema("Action Text HTML to insert")
      )
    end

    def activity_schema
      object_schema(
        id: string_schema("Event id"), action: string_schema("Event action"), created_at: timestamp_schema("Event timestamp"),
        creator: user_summary_schema, board: board_schema, card_id: string_schema("Card id"),
        title: string_schema("Card title"), url: string_schema("Card or comment URL")
      )
    end

    def page_schema_for(key, item)
      object_schema({
        key => array_of_schema(item),
        page: integer_schema("Current page"),
        next_page: nullable_schema(integer_schema("Next page when more results exist"))
      })
    end
end
