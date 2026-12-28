module Mcp::Toolbox::CardProjection
  include Mcp::CardSummary

  private
    def compact_known_rows(arguments)
      rows = arguments["known"]
      return nil unless arguments.key?("known")

      unless rows.is_a?(Array) && rows.size <= 50 && rows.all? { |row| valid_known_row?(row) }
        raise Mcp::Toolbox::Error.new("known must contain at most 50 card ids and fingerprints", code: -32602)
      end

      known = rows.to_h { |row| [ row.fetch("id"), row.fetch("fingerprint") ] }
      raise Mcp::Toolbox::Error.new("known card ids must be distinct", code: -32602) unless known.size == rows.size

      known
    end

    def valid_known_row?(row)
      row.is_a?(Hash) && row.size == 2 && row["id"].is_a?(String) && row["id"].match?(/\A[0-9a-z]{25}\z/) &&
        row["fingerprint"].is_a?(String) && row["fingerprint"].match?(/\A[0-9a-f]{64}\z/)
    end

    def compact_card_list(account, cards, page, next_page, known)
      rows = cards.map { |card| compact_card_hash(account, card) }
      result = {
        projection: "compact",
        boards: cards.map(&:board).uniq(&:id).map do |board|
          { id: board.id, name: board.name, url: @url_context.board_url(board, script_name: account.slug) }
        end,
        cards: rows,
        page: page,
        next_page: next_page
      }

      if known
        current_ids = rows.map { |row| row.fetch(:id) }
        result[:cards] = rows.select { |row| known[row.fetch(:id)] != row.fetch(:fingerprint) }
        result[:order] = current_ids
        result[:missing] = known.keys - current_ids
      end

      result
    end

    def compact_card_hash(account, card)
      row = card_summary_hash(account, card).except(:uri).merge(
        assignees: card.assignees.select { |assignee| assignee.active? && !assignee.system? }
          .sort_by { |assignee| [ assignee.name.downcase, assignee.id ] }
          .map { |assignee| user_summary_hash(assignee) },
        tags: card.tags.sort_by { |tag| [ tag.title.downcase, tag.id ] }.map(&:hashtag),
        golden: card.golden?,
        step_count: card.steps.size,
        completed_step_count: card.steps.count(&:completed?),
        created_at: card.created_at.utc.iso8601,
        last_active_at: card.last_active_at.utc.iso8601,
        revision: card_revision(card)
      )
      row.merge(fingerprint: Digest::SHA256.hexdigest(JSON.generate(row)))
    end
end
