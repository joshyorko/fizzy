# Hosted connector and Rails MCP parity

Compared with the [Fizzy connector guide](https://www.fizzy.do/ai) and the [hosted v0.2.13 catalog](https://www.fizzy.do/ai/tools) on 2026-12-27. Each row represents a hosted operation. The baseline is the 31-tool fork after #224 (`97f70c142`). A dash means there was no equivalent tool. The Rails column identifies where the operation is implemented or authorized.

Use the [local catalog](../api/sections/mcp.md#tools-and-scopes) for argument names. The hosted connector binds access to one account. Here an account-bound OAuth grant defaults to that account. Pass `account_id` for a multi-account token and always pair a card number with its account. Use the UUID to avoid ambiguity.

| Hosted | After #224 | Rails | Local operation |
| --- | --- | --- | --- |
| `list_boards` | board_list | Board.ordered_by_recently_accessed | board_list |
| `get_board` | board_show | Board::Publishable | board_show with publication details |
| `create_board` | board_create | Board::Accessible | board_create |
| `update_board` | — | Board::Accessible, Board::Entropic | board_update and board_access_update |
| `delete_board` | — | Board#destroy! | board_delete |
| `update_board_auto_postpone` | — | Board::Entropic | board_update with auto_postpone_period_in_days |
| `update_board_involvement` | — | Access#involvement | board_involvement |
| `publish_board` | — | Board#publish | board_publish |
| `unpublish_board` | — | Board#unpublish | board_unpublish |
| `list_board_accesses` | board_access_list | Board#accesses | board_access_list for members, user_list for account directory |
| `list_columns` | column_list | Column.sorted | column_list |
| `get_column` | column_list (scan) | Board#columns | column_show |
| `create_column` | column_create | Board#columns | column_create |
| `update_column` | column_update | Column::Colored | column_update |
| `delete_column` | — | Column#destroy! | column_delete |
| `move_column_left` | — | Column#move_left | column_reorder left |
| `move_column_right` | — | Column#move_right | column_reorder right |
| `list_column_cards` | card_list | Card::Triageable | card_list with column_id |
| `list_stream_cards` | card_list | Card.awaiting_triage | card_list with indexed_by=maybe |
| `list_postponed_cards` | card_list | Card.postponed | card_list with indexed_by=not_now |
| `list_closed_cards` | card_list | Card.closed | card_list with indexed_by=closed |
| `list_cards` | card_list | Card.indexed_by | card_list with history and assignee filters |
| `search_cards` | search, card_list | User#search | search, card_list with query |
| `get_card` | card_show, fetch | Card.preloaded | card_show, fetch |
| `create_card` | card_create | Board#cards | card_create |
| `update_card` | card_update | Card#description | card_update |
| `create_attachment` | attachment_create | ActiveStorage::Blob | attachment_create for a destination board |
| `delete_card` | — | User#can_administer_card? | card_delete |
| `publish_card` | — | Card#publish | card_publish for own draft |
| `move_card` | card_move_to_board | Card#move_to | card_move_to_board with destination board_id |
| `triage_card` | move_card | Card#triage_into | move_card with column_id |
| `un_triage_card` | move_card | Card#send_back_to_triage | move_card target=maybe |
| `postpone_card` | move_card | Card#postpone | move_card target=not_now |
| `close_card` | move_card | Card#close | move_card target=done |
| `reopen_card` | move_card (changes column) | Card#reopen | card_reopen |
| `assign_card` | card_assign | Card#toggle_assignment | card_assign with assigned |
| `self_assign_card` | account_list, card_assign | Card#toggle_assignment | card_assign using account_list user.id |
| `tag_card` | card_update (add) | Card::Taggable | card_update with tag_titles, card_tag_remove with tag_id |
| `gold_card` | card_update | Card#gild | card_update golden=true |
| `ungold_card` | card_update | Card#ungild | card_update golden=false |
| `pin_card` | card_pin | Card#pin_by | card_pin pinned=true |
| `unpin_card` | card_pin | Card#unpin_by | card_pin pinned=false |
| `list_pins` | pin_list | User#pins | pin_list |
| `watch_card` | card_watch | Card#watch_by | card_watch watching=true |
| `unwatch_card` | card_watch | Card#unwatch_by | card_watch watching=false |
| `mark_card_read` | — | Card#read_by | card_read_state read=true |
| `mark_card_unread` | — | Card#unread_by | card_read_state read=false |
| `delete_card_image` | — | Card#image | card_image_remove |
| `list_steps` | step_list | Card#steps | step_list |
| `get_step` | step_list (scan) | Card#steps | step_show |
| `create_step` | step_create | Card#steps | step_create |
| `update_step` | step_update | Step#update! | step_update |
| `delete_step` | — | Step#destroy! | step_delete |
| `list_comments` | comment_list | Card#comments | comment_list |
| `get_comment` | comment_list (scan) | Card#comments | comment_show |
| `create_comment` | comment_create | Card#comments | comment_create |
| `update_comment` | comment_update | Comment#creator | comment_update on own comment |
| `delete_comment` | — | Comment#creator | comment_delete on own comment |
| `list_card_reactions` | — | Card#reactions | reaction_list |
| `create_card_reaction` | — | Card#reactions | reaction_create |
| `delete_card_reaction` | — | Reaction#reacter | reaction_delete on own reaction |
| `list_comment_reactions` | — | Comment#reactions | reaction_list with comment_id |
| `create_comment_reaction` | — | Comment#reactions | reaction_create with comment_id |
| `delete_comment_reaction` | — | Reaction#reacter | reaction_delete with comment_id on own reaction |
| `list_tags` | tag_list | Tag.alphabetically | tag_list |
| `list_activities` | activity_list | User#accessible_events | activity_list |
| `get_notification_tray` | — | Notification.unread | notification_tray |
| `list_notifications` | — | User#notifications | notification_list |
| `read_notification` | — | Notification#read | notification_mark_read |
| `unread_notification` | — | Notification#unread | notification_mark_unread |
| `bulk_read_notifications` | — | Notification.read_all | notification_mark_all_read |
| `get_notification_settings` | — | User::Settings | user_preferences_show |
| `update_notification_settings` | — | User::Settings | user_preferences_update with bundle_email_frequency |
| `get_my_identity` | identity_show, account_list | Identity#users_with_active_accounts | identity_show and account_list |
| `list_users` | user_list | User.active | user_list |
| `get_user` | user_list (scan) | User.active | user_show |
| `update_user` | — | User#can_change? | user_profile_update |
| `delete_user_avatar` | — | User#can_change? | user_avatar_remove |
| `update_my_timezone` | — | User::Settings#timezone | user_preferences_update with timezone_name |
| `get_account_settings` | account_list (name) | Account#entropy | account_settings_show |

## Differences that affect callers

- Use `card_image_assign` after `attachment_create` to set a cover image. Card creation and cover assignment are separate writes. `attachment_list` reports embedded and cover files. Import timestamp overrides on create and update are unavailable.
- The private board editor requires callers to retain their own membership. Column deletion requires an empty column. Account tag changes require an administrator and deletion is limited to unused tags.
- The tray returns at most 100 items. Read state applies to existing notifications. Card lists apply board and visibility filters before paginating distinct search matches. List ordering can differ from the hosted lanes.

- Hosted `move_card` changes boards. Use `card_move_to_board` for that action here. Local `move_card` changes a column or system state.
- Pass a desired state for assignment, watch, pin and gold operations. Omitting `assigned` toggles the current assignment. Repeating a toggle can undo the change.
- Local list tools use a one-based page and a limit of up to 50. They do not implement hosted byte truncation and offset continuation. Follow `next_page`. Card search applies the current user's visibility before returning matches.
- Local user summaries omit other people's email addresses and avatar URLs. The connected identity can retrieve its own email address. A tag title does not grant access to the cards that use it.
- Uploads are bound to the authenticated uploader and destination board. A pending upload does not modify any card. Reuse the returned embed in Action Text. Never paste signed storage URLs into a prompt.
