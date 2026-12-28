require "test_helper"

class Mcp::ReviewSubscriptionTest < ActiveSupport::TestCase
  setup do
    @user = users(:david)
    @board = boards(:writebook)
    @token = identities(:david).access_tokens.create!(description: "Synthetic review", permission: "write")
    @columns = {
      decision: columns(:writebook_review).id,
      recheck: columns(:writebook_triage).id,
      waiting: columns(:writebook_on_hold).id,
      in_progress: columns(:writebook_in_progress).id
    }
  end

  test "configuration is opt-in and activation receives a current accessible card once" do
    with_env "FIZZY_MCP_REVIEW", "false" do
      assert_nil Mcp::ReviewSubscription.configure!(token: @token, user: @user, board: @board, columns: @columns)
    end

    with_env "FIZZY_MCP_REVIEW", "true" do
      subscription = Mcp::ReviewSubscription.configure!(token: @token, user: @user, board: @board, columns: @columns)
      assert subscription.authorized?
      event = Current.with(user: users(:kevin)) do
        cards(:logo).update!(title: "Review this decision")
        cards(:logo).events.reverse_chronologically.first
      end

      assert_difference -> { subscription.items.pending.count }, 1 do
        subscription.receive(event)
        subscription.receive(event)
      end
      assert_equal cards(:logo).column_id, subscription.items.pending.sole.column_id
    end
  end

  test "committed events wake only a currently authorized local queue and close supersedes pending work" do
    with_env "FIZZY_MCP_REVIEW", "true" do
      subscription = subscribe
      card = cards(:logo)
      assert_no_enqueued_jobs only: Mcp::WebhookJob do
        perform_enqueued_jobs only: Mcp::ReviewDeliveryJob do
          Current.with(user: users(:kevin)) { card.triage_into(columns(:writebook_review)) }
          assert_equal @columns[:decision], subscription.items.pending.sole.column_id
          Current.with(user: users(:kevin)) { card.toggle_assignment(users(:david)) }
          assert_equal "card_assigned", subscription.items.pending.sole.event.action
          Current.with(user: users(:kevin)) { card.comments.create!(body: "Review the updated proof") }
          assert_equal "comment_created", subscription.items.pending.sole.event.action
          Current.with(user: users(:kevin)) { card.close }
          assert_empty subscription.items.pending
          assert_empty subscription.items.reviewed
        end
      end
    end
  end

  test "late, duplicate and self deliveries never make stale work actionable" do
    with_env "FIZZY_MCP_REVIEW", "true" do
      subscription = subscribe
      card = cards(:logo)
      first, second = Current.with(user: users(:kevin)) do
        [ :writebook_review, :writebook_on_hold ].map do |column|
          card.triage_into(columns(column))
          card.events.reverse_chronologically.first
        end
      end
      [ second, first, second ].each { |event| Mcp::ReviewDeliveryJob.perform_now(event) }
      assert_equal [ second.id ], subscription.items.pending.pluck(:event_id)
      assert_equal @columns[:waiting], subscription.items.sole.column_id

      Current.with(user: @user) { card.triage_into(columns(:writebook_in_progress)) }
      Mcp::ReviewSubscription.deliver(card.events.reverse_chronologically.first)
      subscription.receive(first)
      assert_empty subscription.items.pending
      assert_empty subscription.items.reviewed
    end
  end

  test "bounded recovery excludes pre-activation and disabled activity, and rejects foreign cursors" do
    with_env "FIZZY_MCP_REVIEW", "true" do
      Current.with(user: users(:kevin)) { cards(:text).update!(title: "Before opt-in") }
      subscription = subscribe
      Current.with(user: users(:kevin)) do
        cards(:logo).update!(title: "First review")
        cards(:layout).update!(title: "Second review")
      end
      cursor = subscription.reconcile!(limit: 1)
      assert cursor
      assert_equal [ cards(:logo).id ], subscription.items.pending.pluck(:card_id)
      assert_nil subscription.reconcile!(limit: 1, after: cursor)
      assert_equal [ cards(:layout).id, cards(:logo).id ].sort, subscription.items.pending.pluck(:card_id).sort
      assert_raises(ActiveRecord::RecordNotFound) { subscription.reconcile!(after: ActiveRecord::Type::Uuid.generate) }

      subscription.disable
      Current.with(user: users(:kevin)) { cards(:text).update!(title: "While paused") }
      subscribe.reconcile!
      assert_empty subscription.items.pending
    end
  end

  test "an event committed after the activation snapshot survives an earlier writer timestamp" do
    with_env "FIZZY_MCP_REVIEW", "true" do
      Current.with(user: users(:kevin)) { cards(:logo).update!(title: "Already committed") }
      subscription = travel(5.seconds) { subscribe }
      travel 2.seconds do
        Current.with(user: users(:kevin)) { cards(:layout).update!(title: "Committed just after the snapshot") }
      end
      subscription.reconcile!
      assert_equal [ cards(:layout).id ], subscription.items.pending.pluck(:card_id)
    end
  end

  test "delivery rechecks membership and the exact token on every retry" do
    with_env "FIZZY_MCP_REVIEW", "true" do
      subscription = subscribe
      Current.with(user: users(:kevin)) { cards(:logo).update!(title: "New decision") }
      event = cards(:logo).events.reverse_chronologically.first
      accesses(:writebook_david).destroy!
      Mcp::ReviewDeliveryJob.perform_now(event)
      assert_empty subscription.items
      @board.accesses.grant_to(@user)
      @token.update!(permission: "read")
      Mcp::ReviewDeliveryJob.perform_now(event)
      assert_empty subscription.items
      @token.destroy!
      Mcp::ReviewDeliveryJob.perform_now(event)
      assert_not Mcp::ReviewSubscription.exists?(subscription.id)
    end
  end

  private
    def subscribe
      Mcp::ReviewSubscription.configure!(token: @token, user: @user, board: @board, columns: @columns)
    end

    def with_env(name, value)
      previous = ENV[name]
      ENV[name] = value
      yield
    ensure
      ENV[name] = previous
    end
end
