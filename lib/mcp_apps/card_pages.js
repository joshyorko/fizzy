"use strict";

function createFizzyCardPages({ state, callTool }) {
  function decode(payload, previous) {
    if (!Array.isArray(payload?.cards)) return null;
    if (payload.projection !== "compact") return payload;
    if (!Array.isArray(payload.boards)) return null;

    let rows = payload.cards;
    if (payload.order || payload.missing) {
      const { order, missing } = payload;
      if (!previous || !Array.isArray(order) || !Array.isArray(missing) || order.length > 50 || new Set(order).size !== order.length) return null;
      const records = new Map(previous.cards.map(card => [ card.id, card ]));
      for (const id of missing) {
        if (!records.delete(id) || order.includes(id)) return null;
      }
      for (const card of rows) records.set(card.id, card);
      if (records.size !== order.length || !order.every(id => records.has(id))) return null;
      rows = order.map(id => records.get(id));
    }

    const boards = new Map(payload.boards.map(board => [ board.id, board ]));
    if (!rows.every(card => boards.has(card.board_id))) return null;
    const cards = rows.map(card => ({
      ...card, board: boards.get(card.board_id),
      column: card.column_id ? { id: card.column_id, name: card.status } : null
    }));
    return { ...payload, cards };
  }

  async function readPage(args, previous, options) {
    const known = previous?.projection === "compact" && previous.cards.map(({ id, fingerprint }) => ({ id, fingerprint }));
    const read = (input, flags) => callTool("card_list", { ...input, account_id: state.accountId }, flags);
    if (known?.length) {
      let unsupported = false;
      const response = await read({ ...args, known }, { ...options, quiet: true, onError: error => { unsupported = error.code === -32602; } });
      if (!options.current() || !response && !unsupported) return null;
      const page = response?.projection === "compact" && !Array.isArray(response.order) ? null : decode(response, previous);
      if (page) return page;
    }
    return decode(await read(args, options));
  }

  async function load(filters, previous, { append = false, retry = true, ...options }) {
    const pages = append ? previous.slice() : [];
    const count = append ? previous.length + 1 : Math.max(1, previous.length);
    let number = append ? previous.at(-1)?.next_page : previous[0]?.page || 1;
    while (number && pages.length < count) {
      const page = await readPage({ ...filters, page: number }, previous[pages.length], options);
      if (!options.current() || !page || page.page !== number) return null;
      pages.push(page);
      number = page.next_page;
    }
    const cards = pages.flatMap(page => page.cards);
    const unique = new Map(cards.map(card => [ card.id, card ]));
    if (unique.size < cards.length && retry) {
      return load(filters, pages.map(({ page }) => ({ page })), { ...options, retry: false });
    }
    return { pages, cards: [...unique.values()], nextPage: number };
  }

  return { decode, load };
}
