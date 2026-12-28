"use strict";

function createFizzyWebMcp({ state, visibleCards, openCard, filter, reveal }) {
  const reference = {
    type: "object", required: [ "number" ], additionalProperties: false,
    properties: { number: { type: "integer", minimum: 1 }, board_id: { type: "string", maxLength: 100 } }
  };
  const tools = [
    [ "fizzy_focus_visible_card", "Open one visible card by number. Include board_id if ambiguous.", reference, focusCard ],
    [ "fizzy_highlight_visible_cards", "Highlight visible cards without sharing them.", {
      type: "object", required: [ "cards" ], additionalProperties: false,
      properties: { cards: { type: "array", minItems: 1, maxItems: 20, items: reference } }
    }, highlightCards ],
    [ "fizzy_filter_visible_cards", "Filter loaded cards. An empty query clears the filter.", {
      type: "object", required: [ "query" ], additionalProperties: false,
      properties: { query: { type: "string", maxLength: 120 } }
    }, filterCards ],
    [ "fizzy_next_unresolved_card", "Open the next loaded card outside Done and Not Now.",
      { type: "object", properties: {}, additionalProperties: false }, nextUnresolvedCard ]
  ];
  let active;
  let rejected;

  function sync() {
    const context = document.modelContext || window.toolManager;
    if (!context?.registerTool || state.displayMode !== "fullscreen" || state.platform !== "desktop" ||
        !state.accountId || ![ "board", "card" ].includes(state.view)) {
      dispose();
    } else if (active?.context !== context && rejected !== context) {
      dispose();
      const registration = { context, controller: new AbortController(), names: [] };
      const fail = () => {
        if (active === registration) {
          rejected = context;
          dispose();
        }
      };
      active = registration;
      try {
        for (const [ name, description, inputSchema, action ] of tools) {
          const execute = async (input, options) => {
            if (active !== registration || options?.signal?.aborted || state.busy || !input || typeof input !== "object") {
              return text("The board is unavailable or busy.");
            }
            return action(input);
          };
          const definition = { name, description, inputSchema, execute, annotations: { readOnlyHint: true } };
          if (context === window.toolManager) {
            definition.naturalLanguageProperties = { description, inputSchema, outputSchema: { type: "object" } };
          }
          const result = context.registerTool(definition, { signal: registration.controller.signal });
          registration.names.push(name);
          result?.catch?.(fail);
        }
      } catch {
        fail();
      }
    }
  }

  function dispose() {
    if (!active) return;
    const { context, controller, names } = active;
    active = null;
    controller.abort();
    for (const name of names) {
      try { context.unregisterTool?.(name)?.catch?.(() => {}); } catch {}
    }
  }

  function resolve(number, boardId, cards = visibleCards()) {
    if (!Number.isSafeInteger(number) || number < 1 || boardId !== undefined && typeof boardId !== "string") return { message: "Invalid card reference." };
    const matches = cards.filter(card => card.number === number && (!boardId || card.board?.id === boardId));
    if (matches.length === 1) return { card: matches[0] };
    return { message: matches.length ? "Choose a board_id for this number." : "This card is not visible." };
  }

  async function focusCard({ number, board_id }) {
    const { card, message } = resolve(number, board_id);
    if (!card) return text(message);
    reveal([ card ]);
    await openCard(card);
    return text(state.selectedCard?.id === card.id ? "Opened #" + card.number : "This card is unavailable.");
  }

  function highlightCards({ cards: requested }) {
    if (!Array.isArray(requested) || !requested.length || requested.length > 20 || requested.some(card => !card)) return text("Choose 1 to 20 cards.");
    const visible = visibleCards();
    const resolved = requested.map(item => resolve(item.number, item.board_id, visible));
    const issue = resolved.find(result => !result.card);
    if (issue) return text(issue.message);

    state.highlights = new Set(resolved.map(result => result.card.id));
    reveal(resolved.map(result => result.card));
    const count = state.highlights.size;
    return text(`Highlighted ${count} visible card${count === 1 ? "" : "s"}.`);
  }

  function filterCards({ query }) {
    if (typeof query !== "string" || query.length > 120) return text("Use a filter of up to 120 characters.");
    filter(query);
    return text(query ? `Filtered visible cards by “${query}”.` : "Cleared the visible card filter.");
  }

  function nextUnresolvedCard() {
    const cards = visibleCards();
    const start = cards.findIndex(card => card.id === state.selectedCard?.id) + 1;
    const next = [ ...cards.slice(start), ...cards.slice(0, start) ].find(card =>
      card.id !== state.selectedCard?.id && (card.column || ![ "Done", "Not Now" ].includes(card.status)));
    return next ? focusCard({ number: next.number, board_id: next.board?.id }) : text("No other unresolved cards are visible.");
  }

  function text(value) {
    return { content: [ { type: "text", text: value } ] };
  }

  return { sync, dispose };
}
