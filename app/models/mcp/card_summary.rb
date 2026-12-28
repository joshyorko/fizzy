module Mcp::CardSummary
  private
    def card_summary_hash(account, card)
      {
        id: card.id,
        number: card.number,
        title: card.title,
        uri: "fizzy://accounts/#{account.id}/cards/#{card.id}",
        url: @url_context.card_url(card, script_name: account.slug),
        board_id: card.board_id,
        column_id: card.active_workflow_column&.id,
        status: card.board_column_name
      }
    end
end
