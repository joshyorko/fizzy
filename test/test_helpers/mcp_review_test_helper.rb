module McpReviewTestHelper
  def with_pending_review
    prior = ENV["FIZZY_MCP_REVIEW"]
    ENV["FIZZY_MCP_REVIEW"] = "true"
    card = cards(:logo)
    subscription = Mcp::ReviewSubscription.configure!(token: Identity::AccessToken.find_honored(@write_token),
      user: users(:david), board: card.board, columns: {
        decision: columns(:writebook_review).id, recheck: columns(:writebook_triage).id,
        waiting: columns(:writebook_on_hold).id, in_progress: columns(:writebook_in_progress).id
      })
    Current.with(user: users(:kevin)) { card.triage_into(columns(:writebook_review)) }
    subscription.reconcile!
    assert_equal card.id, subscription.items.pending.sole.card_id
    assert_no_difference -> { card.comments.by_user.count } do
      yield subscription
    end
  ensure
    ENV["FIZZY_MCP_REVIEW"] = prior
  end
end
