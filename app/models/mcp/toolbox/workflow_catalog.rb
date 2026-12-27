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
          board_id: string_schema("Board id"), creator_id: string_schema("Event creator id"),
          board_ids: array_schema("Board IDs"), creator_ids: array_schema("Event creator IDs")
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
      ] + parity_definitions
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

    def parity_definitions
      account = { account_id: string_schema("Account id or account slug") }
      board = account.merge(board_id: string_schema("Board id"))
      card = account.merge(card_id: string_schema("Card id or card number"))
      confirmation = boolean_schema("Must be true after the user explicitly confirms this operation")

      [
        read_tool("notification_list", "List notifications", "List the connected user's notifications, optionally filtered to unread.", account.merge(unread: boolean_schema("Only unread notifications"), page: page_schema, limit: integer_schema("Maximum results")), required: %w[ account_id ]),
        write_tool("notification_mark_read", "Mark notification read", "Mark one of your notifications as read.", account.merge(notification_id: string_schema("Notification id")), required: %w[ account_id notification_id ], idempotent: true),
        write_tool("notification_mark_unread", "Mark notification unread", "Mark one of your notifications as unread.", account.merge(notification_id: string_schema("Notification id")), required: %w[ account_id notification_id ], idempotent: true),
        write_tool("notification_mark_all_read", "Mark all notifications read", "Mark all of your account notifications as read.", account, required: %w[ account_id ], idempotent: true),
        read_tool("reaction_list", "List reactions", "List reactions on an accessible card or comment.", card.merge(comment_id: string_schema("Optional comment id")), required: %w[ card_id ]),
        write_tool("reaction_create", "Add reaction", "Add an emoji reaction to an accessible card or comment.", card.merge(comment_id: string_schema("Optional comment id"), content: string_schema("Emoji or reaction text")), required: %w[ card_id content ]),
        write_tool("reaction_delete", "Remove reaction", "Remove your own reaction from an accessible card or comment. Requires explicit confirmation.", card.merge(comment_id: string_schema("Optional comment id"), reaction_id: string_schema("Reaction id"), confirmed: confirmation), required: %w[ card_id reaction_id confirmed ], destructive: true),
        write_tool("tag_create", "Create tag", "Create an account tag by applying it to an accessible card.", card.merge(title: string_schema("Tag title, with or without #")), required: %w[ card_id title ], idempotent: true),
        write_tool("tag_update", "Rename tag", "Rename an account tag. Existing cards retain the tag. Requires explicit confirmation.", account.merge(tag_id: string_schema("Tag id"), title: string_schema("New tag title"), confirmed: confirmation), required: %w[ account_id tag_id title confirmed ], destructive: true, idempotent: true),
        write_tool("tag_delete", "Delete unused tag", "Delete an unused account tag. Tags with card associations cannot be deleted. Requires explicit confirmation.", account.merge(tag_id: string_schema("Tag id"), confirmed: confirmation), required: %w[ account_id tag_id confirmed ], destructive: true),
        write_tool("board_access_update", "Update board access", "Grant or revoke one active account member's access to a board. Requires explicit confirmation.", board.merge(user_id: string_schema("Active account member id"), access: string_schema("grant or revoke"), involvement: string_schema("access_only or watching"), confirmed: confirmation), required: %w[ account_id board_id user_id access confirmed ], destructive: true, idempotent: true),
        write_tool("board_update", "Update board settings", "Update a board name, all-account access, or auto-postpone period. Access changes require explicit confirmation.", board.merge(name: string_schema("Board name"), all_access: boolean_schema("Whether all account members can access the board"), auto_postpone_period_in_days: { type: "integer", description: "Automatic postponement period in days" }, confirmed: confirmation), required: %w[ account_id board_id ], destructive: true, idempotent: true),
        write_tool("board_publish", "Publish board", "Make this board publicly visible. Requires explicit confirmation.", board.merge(confirmed: confirmation), required: %w[ account_id board_id confirmed ], destructive: true, idempotent: true),
        write_tool("board_unpublish", "Unpublish board", "Remove public access to this board. Requires explicit confirmation.", board.merge(confirmed: confirmation), required: %w[ account_id board_id confirmed ], destructive: true, idempotent: true),
        read_tool("user_preferences_show", "Show user preferences", "Show the connected user's time zone and notification email frequency.", account, required: %w[ account_id ]),
        write_tool("user_preferences_update", "Update user preferences", "Update the connected user's IANA time zone and/or notification email frequency.", account.merge(timezone_name: string_schema("IANA time zone name"), bundle_email_frequency: string_schema("never, every_few_hours, daily, or weekly")), required: %w[ account_id ], idempotent: true),
        write_tool("step_delete", "Delete checklist step", "Delete a checklist step. Requires explicit confirmation.", card.merge(step_id: string_schema("Step id"), confirmed: confirmation), required: %w[ card_id step_id confirmed ], destructive: true),
        write_tool("comment_delete", "Delete comment", "Delete your own comment. Requires explicit confirmation.", card.merge(comment_id: string_schema("Comment id"), confirmed: confirmation), required: %w[ card_id comment_id confirmed ], destructive: true),
        write_tool("column_delete", "Delete workflow column", "Delete an empty workflow column. Requires explicit confirmation.", board.merge(column_id: string_schema("Column id"), confirmed: confirmation), required: %w[ account_id board_id column_id confirmed ], destructive: true),
        write_tool("card_delete", "Delete card", "Permanently delete a card. Requires explicit confirmation.", card.merge(confirmed: confirmation), required: %w[ card_id confirmed ], destructive: true)
      ]
    end

    def page_schema_for(key, item)
      object_schema({
        key => array_of_schema(item),
        page: integer_schema("Current page"),
        next_page: nullable_schema(integer_schema("Next page when more results exist"))
      })
    end
end
