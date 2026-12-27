# What Fizzy's own card previews show beyond the public card payload. Only the widget receives it, in result
# metadata, for cards the caller has already been authorized to read.
module Mcp::Toolbox::CardDetails
  private
    def card_details(cards)
      ActiveRecord::Associations::Preloader.new(records: cards, associations: [ closure: :user, not_now: :user ]).call
      comments = Comment.by_user.where(card_id: cards.map(&:id)).group(:card_id).count

      cards.to_h do |card|
        [ card.id, {
          creator: user_summary_hash(card.creator),
          comments: comments.fetch(card.id, 0),
          boosts: card.reactions.size,
          attachments: card.has_attachments?,
          stamp: card_stamp(card)
        }.compact ]
      end
    end

    def card_stamp(card)
      if card.closed?
        { at: card.closed_at.utc.iso8601, by: card.closed_by&.familiar_name }
      elsif card.postponed?
        { at: card.postponed_at.utc.iso8601, by: card.postponed_by&.familiar_name, system: card.postponed_by&.system? || false }
      end
    end
end
