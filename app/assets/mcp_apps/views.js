"use strict";

// Draws the workspace from `state` with Fizzy's own card and column markup. Every change redraws, so inputs and
// editors that hold work in progress live in `state` and are put back with their focus and selection.
function createFizzyViews({ state, root, integration, richText, actions }) {
  const LANE_WIDTH = 216;
  const FOLDED_WIDTH = 48;
  const LIST_LIMIT = 5;

  let openedId = null;
  const isFullscreen = () => state.displayMode === "fullscreen";
  const isNarrow = () => window.innerWidth < 640;
  const isBoard = () => Boolean(state.board) && !state.crossBoard;
  const isOpen = () => Boolean(state.selectedCard) && (isFullscreen() || state.view === "card");

  const search = el("input", "fz-search__input");
  search.type = "search";
  search.name = "filter";
  search.placeholder = "Filter these cards…";
  search.setAttribute("aria-label", "Filter cards");
  search.addEventListener("input", event => { if (!event.isComposing) filter(); });
  search.addEventListener("compositionend", filter);
  search.addEventListener("keydown", event => {
    if (event.key === "Enter" && state.nextPage && state.filterQuery.trim()) actions.searchBoard();
  });

  function filter() {
    state.filterQuery = search.value;
    state.listLimit = LIST_LIMIT;
    render();
  }

  // Lanes, in the order Fizzy shows them

  function lanes() {
    return [
      { key: "system:not_now", label: "Not Now", color: "var(--color-ink-light)", className: "cards--on-deck" },
      { key: "system:maybe", label: "Maybe?", color: "oklch(var(--lch-blue-medium))", className: "cards--maybe", canAdd: true },
      ...state.columns.map(column => ({ key: "column:" + column.id, columnId: column.id, label: column.name, color: columnColor(column), className: "cards--doing", canAdd: true })),
      { key: "system:done", label: "Done", color: "var(--color-ink-light)", className: "cards--closed" }
    ];
  }

  function columnColor(column) {
    return /^var\(--color-card-(?:default|[1-8])\)$/.test(column?.color) ? column.color : "var(--color-card-default)";
  }

  function cardColor(card) {
    if (card.column) return columnColor(card.column);
    return isParked(card) ? "var(--color-ink-dark)" : "oklch(var(--lch-blue-medium))";
  }

  function isParked(card) {
    return !card.column && [ "Done", "Not Now" ].includes(card.status);
  }

  function inLane(card, lane) {
    return lane.columnId ? card.column?.id === lane.columnId : !card.column && card.status === lane.label;
  }

  function filteredCards() {
    const query = state.filterQuery.trim().toLowerCase();
    const found = state.found?.query === state.filterQuery.trim() ? state.found.ids : new Set();
    return state.cards.filter(card => {
      const words = [ "#" + card.number, card.title, card.status, ...(card.tags || []), ...(card.assignees || []).map(person => person.name) ];
      return !query || found.has(card.id) || words.join(" ").toLowerCase().includes(query);
    });
  }

  // Empty lanes fold into Fizzy's narrow strips. Then the parked lanes give way until the rest fit.
  function foldedLanes(all, cards) {
    const isFolded = new Map(all.map(lane => {
      const empty = !cards.some(card => inLane(card, lane));
      const keepsAddButton = lane.key === "system:maybe" && state.canWrite && !state.filterQuery.trim();
      return [ lane.key, state.foldedLanes.get(lane.key) ?? (empty && !keepsAddButton) ];
    }));
    const width = () => all.reduce((sum, lane) => sum + (isFolded.get(lane.key) ? FOLDED_WIDTH : LANE_WIDTH + 8), 32);
    for (const key of [ "system:done", "system:not_now" ]) {
      if (width() > window.innerWidth && !state.foldedLanes.has(key)) isFolded.set(key, true);
    }
    if (state.composer) isFolded.set(state.composer, false);
    return isFolded;
  }

  // Screen

  function render() {
    const restore = preserve();
    const screen = [ renderHeader() ];
    root.dataset.view = state.view;
    root.dataset.open = String(isOpen());
    root.setAttribute("aria-busy", String(state.busy));
    if (search.value !== state.filterQuery) search.value = state.filterQuery;

    if (state.view === "picker") screen.push(integration.picker());
    else if (state.view === "loading") screen.push(el("div", "fizzy-empty", "Waiting for Fizzy…"));
    else if (!isFullscreen() && isOpen()) screen.push(renderCard(state.selectedCard));
    else screen.push(isFullscreen() && isBoard() ? renderBoard() : renderList());

    if (isFullscreen() && isOpen()) {
      for (const node of screen) node.inert = true;
      screen.push(renderOverlay(state.selectedCard));
    }
    if (!isOpen()) screen.push(integration.review(), integration.tray());

    root.replaceChildren(...screen.filter(Boolean));
    openedId = isOpen() ? state.selectedCard.id : null;
    restore();
    integration.rendered();
    actions.resized();
  }

  function preserve() {
    const active = document.activeElement;
    const key = active?.dataset?.key;
    const caret = "selectionStart" in active ? [ active.selectionStart, active.selectionEnd ] : null;
    const selection = getSelection();
    const range = active.isContentEditable && selection.rangeCount ? selection.getRangeAt(0) : null;
    const points = range && [ range.startContainer, range.startOffset, range.endContainer, range.endOffset ];
    const scrolls = new Map(Array.from(root.querySelectorAll("[data-scroll]"), node => [ node.dataset.scroll, [ node.scrollLeft, node.scrollTop ] ]));

    return () => {
      for (const node of root.querySelectorAll("[data-scroll]")) {
        const [ left, top ] = scrolls.get(node.dataset.scroll) || [ centered(node), 0 ];
        node.scrollTo({ left, top, behavior: "instant" });
      }
      showActiveLane();
      const target = root.contains(active) ? active : key && find("key", key);
      if (!target || target === document.body || target.closest("[inert]")) return;
      target.focus({ preventScroll: true });
      if (caret && caret[0] !== null && target.setSelectionRange) target.setSelectionRange(...caret);
      if (points && target.contains(points[0])) selection.setBaseAndExtent(...points);
    };
  }

  function centered(node) {
    const current = node.querySelector(".card__column-name--current");
    return current ? current.offsetLeft - (node.clientWidth - current.offsetWidth) / 2 : 0;
  }

  function find(name, value) {
    return Array.from(root.querySelectorAll(`[data-${name}]`)).find(node => node.dataset[name] === value);
  }

  function keyed(node, key) {
    node.dataset.key = key;
    return node;
  }

  function renderHeader() {
    const header = el("header", "fz-header");
    const count = state.cards.length + (state.nextPage ? "+" : "");
    let title = "Fizzy";
    if (state.view === "card" && !isFullscreen() && state.selectedCard) title = null;
    else if (state.view !== "picker" && state.view !== "loading") title = isBoard() ? state.board.name : "Cards";

    if (title === null) {
      const boardName = state.selectedCard.board?.name;
      header.append(keyed(button(boardName || "Back to cards", { icon: "arrow-left", className: "fz-back", onClick: actions.closeCard }), "back"));
    } else {
      const heading = el("h1", "fz-title", integration.switcher(title) || el("span", "overflow-ellipsis", title));
      if (state.view === "board" && !isFullscreen()) heading.append(el("small", null, count));
      if (state.view === "board" && isBoard()) {
        const factory = el("fizzy-factory");
        factory.dataset.board = state.board.id;
        heading.append(factory);
      }
      header.append(heading);
    }

    const showsCards = state.view !== "picker" && state.view !== "loading";
    if (showsCards && isFullscreen()) header.append(renderSearch());

    const tools = el("div", "fz-tools");
    if (showsCards && !state.canWrite) tools.append(el("span", "fz-badge", icon("lock"), "Read-only"));
    if (showsCards && !isFullscreen() && !isOpen() && state.canWrite && isBoard()) {
      tools.append(keyed(button("Add a card", { icon: "add", compact: true, onClick: () => actions.compose("system:maybe") }), "add"));
    }
    if (showsCards) {
      tools.append(keyed(button(state.busy ? "Updating…" : "Refresh", { icon: "refresh", compact: true, className: "fz-refresh", disabled: state.busy, onClick: actions.refresh }), "refresh"));
    }
    if (state.availableDisplayModes.includes(isFullscreen() ? "inline" : "fullscreen")) {
      const opensBoard = !isFullscreen() && !isOpen() && isBoard();
      const label = isFullscreen() ? "Exit fullscreen" : opensBoard ? "Open board" : "Fullscreen";
      tools.append(keyed(button(label, { icon: isFullscreen() ? "collapse" : "expand", compact: !opensBoard, onClick: actions.toggleDisplayMode }), "display"));
    }
    header.append(tools);
    return header;
  }

  function renderSearch() {
    return el("label", "fz-search", icon("search"), search);
  }

  // Board

  function renderBoard() {
    const all = lanes();
    const cards = filteredCards();
    const isFolded = isNarrow() ? new Map() : foldedLanes(all, cards);
    const count = lane => cards.filter(card => inLane(card, lane)).length;

    const board = el("div", "card-columns fizzy-kanban");
    board.dataset.scroll = "board:" + state.board.id;
    board.append(...all.map(lane => renderLane(lane, all, cards.filter(card => inLane(card, lane)), isFolded.get(lane.key))));

    const main = el("main", "fz-board");
    if (isNarrow()) {
      if (cards.length && !all.some(lane => lane.key === state.activeLane)) state.activeLane = firstLane(all, count).key;
      main.append(renderLaneTabs(all, count, lane => lane.key === state.activeLane, lane => {
        state.activeLane = lane.key;
        showActiveLane("smooth");
      }));
      board.addEventListener("scroll", () => trackActiveLane(board), { passive: true });
    }
    main.append(board);
    const more = renderMore();
    if (more) main.append(more);
    return main;
  }

  function firstLane(all, count) {
    const [ notNow, ...rest ] = all;
    return rest.slice(0, -1).find(count) || [ notNow, rest.at(-1) ].find(count) || rest[0];
  }

  // The strips from the board, turned on their side. They filter in chat and switch lanes on a phone.
  function renderLaneTabs(all, count, isCurrent, select, attribute = "aria-current") {
    const most = Math.max(1, ...all.map(count));
    const tabs = el("nav", "fz-lanes");
    tabs.dataset.scroll = "lanes";
    tabs.setAttribute("aria-label", "Columns");
    for (const lane of all) {
      const tab = keyed(el("button", "fz-lanes__tab", el("span", null, lane.label), el("b", null, String(count(lane)))), "tab:" + lane.key);
      tab.type = "button";
      tab.dataset.lane = lane.key;
      tab.style.setProperty("--card-color", lane.color);
      tab.style.setProperty("--fill", Math.round(count(lane) / most * 100) + "%");
      tab.setAttribute(attribute, String(isCurrent(lane)));
      tab.addEventListener("click", () => select(lane));
      tabs.append(tab);
    }
    return tabs;
  }

  function showActiveLane(behavior = "instant") {
    const board = root.querySelector(".fizzy-kanban");
    const lane = board && isNarrow() && find("destination", state.activeLane || "");
    if (!lane) return;
    board.scrollTo({ left: lane.offsetLeft - (board.clientWidth - lane.clientWidth) / 2, behavior });
    markActiveTab();
  }

  function trackActiveLane(board) {
    const middle = board.scrollLeft + board.clientWidth / 2;
    const lane = Array.from(board.children).find(node => node.offsetLeft + node.offsetWidth > middle);
    if (!lane || lane.dataset.destination === state.activeLane) return;
    state.activeLane = lane.dataset.destination;
    markActiveTab();
  }

  function markActiveTab() {
    for (const tab of root.querySelectorAll(".fz-lanes__tab")) {
      const current = tab.dataset.lane === state.activeLane;
      tab.setAttribute("aria-current", String(current));
      if (current) tab.parentElement.scrollTo({ left: tab.offsetLeft - (tab.parentElement.clientWidth - tab.clientWidth) / 2 });
    }
  }

  function renderLane(lane, all, cards, folded) {
    const section = el("section", `cards fizzy-lane ${lane.className} ${folded ? "is-collapsed" : "is-expanded"}`);
    section.style.setProperty("--card-color", lane.color);
    section.dataset.destination = lane.key;
    if (lane.columnId) section.dataset.columnId = lane.columnId;
    section.setAttribute("aria-label", lane.label + " column");
    acceptDrops(section, lane);

    const expander = keyed(el("button", "cards__expander btn btn--plain",
      el("span", "cards__expander-count", String(cards.length)),
      el("h2", "cards__expander-title", el("span", "overflow-ellipsis", lane.label), icon("collapse"))), "lane:" + lane.key);
    expander.type = "button";
    expander.style.setProperty("--card-count", Math.min(cards.length, 15));
    expander.setAttribute("aria-expanded", String(!folded));
    expander.title = (folded ? "Expand " : "Collapse ") + lane.label;
    expander.addEventListener("click", () => {
      state.foldedLanes.set(lane.key, !folded);
      render();
    });

    const heading = el("header", "cards__header", expander);
    const container = el("div", "cards__transition-container", heading);
    section.append(container);
    if (folded) return section;

    const composing = state.composer === lane.key && state.canWrite;
    const add = () => actions.compose(lane.key);
    if (lane.canAdd && state.canWrite && lane.columnId) {
      heading.append(keyed(button("Add a card to " + lane.label, { icon: "add", compact: true, className: "fz-lane-add", onClick: add }), "add:" + lane.key));
    }

    const list = el("div", "cards__list");
    list.dataset.scroll = lane.key;
    if (composing) list.append(renderComposer(lane));
    else if (lane.canAdd && state.canWrite && (lane.key === "system:maybe" || isNarrow())) {
      list.append(el("div", "board-tools card fz-add-card", keyed(button("Add a card", { className: "btn--link", onClick: add }), "add-card:" + lane.key)));
    }
    const ordered = [ ...cards.filter(card => card.golden), ...cards.filter(card => !card.golden) ];
    list.append(...ordered.map(card => renderTile(card, lane, all)));
    if (!cards.length && !composing) list.append(el("div", "blank-slate blank-slate--drag", state.canWrite && !isNarrow() ? "Drag cards here" : "No cards here"));
    container.append(list);
    return section;
  }

  function acceptDrops(section, lane) {
    const hover = on => section.classList.toggle("drag-and-drop__hover-container", on);
    section.addEventListener("dragover", event => {
      event.preventDefault();
      const card = state.cards.find(item => item.id === state.draggedCardId);
      hover(Boolean(card) && !inLane(card, lane));
    });
    section.addEventListener("dragleave", event => { if (!section.contains(event.relatedTarget)) hover(false); });
    section.addEventListener("drop", event => {
      event.preventDefault();
      hover(false);
      const id = state.draggedCardId;
      state.draggedCardId = null;
      if (!id || id !== event.dataTransfer?.getData("text/fizzy-card-id")) return;
      const card = state.cards.find(item => item.id === id);
      if (card && (!card.board || card.board.id === state.board?.id) && !inLane(card, lane)) actions.move(card, lane.key);
    });
  }

  function renderTile(card, lane, all) {
    const tile = el("article", "card fizzy-card-item" + (card.golden ? " golden-effect" : "") + (isParked(card) ? " card--postponed" : ""));
    tile.dataset.cardId = card.id;
    tile.style.setProperty("--card-color", cardColor(card));
    tile.draggable = state.canWrite;

    const body = el("div", "card__body", el("div", "card__content", el("h3", "card__title", card.title)));
    tile.append(renderOpener(card, lane, all), renderCardHeader(card), body);
    const people = renderPeople(card);
    if (people) tile.append(el("footer", "card__footer fz-tile__footer", people));
    const attach = integration.select(card);
    if (attach) tile.append(attach);

    tile.addEventListener("dragstart", event => {
      if (!state.canWrite || state.busy) return event.preventDefault();
      state.draggedCardId = card.id;
      event.dataTransfer.effectAllowed = "move";
      event.dataTransfer.setData("text/fizzy-card-id", card.id);
      requestAnimationFrame(() => tile.classList.add("drag-and-drop__dragged-item"));
    });
    tile.addEventListener("dragend", () => {
      state.draggedCardId = null;
      tile.classList.remove("drag-and-drop__dragged-item");
      for (const node of root.querySelectorAll(".fizzy-lane")) node.classList.remove("drag-and-drop__hover-container");
    });
    return tile;
  }

  // A link rather than a button, because Firefox won't start a drag from a button.
  function renderOpener(card, lane, all) {
    const opener = keyed(el("a", "card__link fz-opener"), "card:" + card.id);
    opener.draggable = false;
    opener.tabIndex = 0;
    opener.setAttribute("role", "button");
    opener.setAttribute("aria-label", `#${card.number} ${card.title}`);
    if (lane && state.canWrite) opener.setAttribute("aria-keyshortcuts", "Shift+ArrowLeft Shift+ArrowRight");
    opener.addEventListener("click", () => actions.open(card));
    opener.addEventListener("keydown", event => {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        actions.open(card);
      } else if (lane && event.key.startsWith("Arrow")) navigateBoard(event, card, lane, all);
    });
    return opener;
  }

  // Arrows walk the board. Holding Shift carries the card along.
  function navigateBoard(event, card, lane, all) {
    const step = { ArrowLeft: -1, ArrowUp: -1, ArrowRight: 1, ArrowDown: 1 }[event.key];
    const sideways = event.key === "ArrowLeft" || event.key === "ArrowRight";
    event.preventDefault();
    if (event.shiftKey) {
      const destination = sideways && all[all.indexOf(lane) + step];
      if (destination && state.canWrite) actions.move(card, destination.key);
      return;
    }
    const openers = section => Array.from(section.querySelectorAll(".fz-opener"));
    const current = event.currentTarget.closest(".fizzy-lane");
    const index = openers(current).indexOf(event.currentTarget);
    if (!sideways) return openers(current)[index + step]?.focus();
    const sections = Array.from(root.querySelectorAll(".fizzy-lane"));
    for (let next = sections.indexOf(current) + step; sections[next]; next += step) {
      const choices = openers(sections[next]);
      if (choices.length) return choices[Math.min(index, choices.length - 1)].focus();
    }
  }

  function renderCardHeader(card, { perma } = {}) {
    const tab = el("div", "card__board", el("span", "card__id", String(card.number)));
    if (card.board?.name && (perma || state.crossBoard)) tab.append(el("div", "card__board-name", el("span", "overflow-ellipsis", card.board.name)));
    const header = el("header", "card__header", tab);
    if (card.golden) header.append(goldenMark());
    if (card.tags?.length) header.append(el("div", "card__tags", el("span", "card__tag overflow-ellipsis", card.tags.map(tag => tag.replace(/^#/, "")).join(", "))));
    const steps = !perma && renderStepCount(card);
    if (steps) header.append(steps);
    return header;
  }

  function goldenMark() {
    const mark = icon("golden-ticket");
    mark.classList.add("fz-golden");
    mark.title = "Golden ticket";
    mark.setAttribute("role", "img");
    mark.setAttribute("aria-label", "Golden ticket");
    mark.removeAttribute("aria-hidden");
    return mark;
  }

  function renderStepCount(card) {
    if (!card.steps?.length) return null;
    const done = card.steps.filter(step => step.completed).length;
    return el("div", "card__steps fz-steps-count", el("span", "steps__icon", icon("check")), el("strong", null, `${done}/${card.steps.length}`));
  }

  function renderPeople(card) {
    if (!card.assignees?.length) return null;
    const names = card.assignees.map(person => person.name.replace(/^(\S+)\s+(.+)$/, (_, first, rest) => first + " " + rest.split(/\s+/).map(name => name[0] + ".").join("")));
    return el("div", "fz-people", el("span", "fz-people__avatars", ...card.assignees.slice(0, 4).map(avatar)), el("span", "overflow-ellipsis", names.join(" / ")));
  }

  function renderComposer(lane) {
    const { title, body } = actions.draftCard(lane.key);
    const form = el("div", "card fz-composer", el("div", "card__title", title), body.field, el("div", "fz-row",
      button("Add card", { className: "btn--link", disabled: state.busy, onClick: () => actions.create(lane.key) }),
      button("Cancel", { onClick: actions.cancelCompose })));
    form.style.setProperty("--card-color", lane.color);
    return form;
  }

  function renderMore() {
    if (!state.nextPage) return null;
    const row = el("div", "fz-more");
    if (state.filterQuery.trim()) {
      if (state.found?.query === state.filterQuery.trim()) return null;
      row.append(el("span", null, "Filtering the cards loaded so far."), keyed(button("Search the whole board", { icon: "search", disabled: state.busy, onClick: actions.searchBoard }), "more"));
    } else row.append(keyed(button("Load more cards", { disabled: state.busy, onClick: actions.loadMore }), "more"));
    return row;
  }

  // Chat result

  function renderList() {
    const panel = el("main", "fz-results");
    const all = isBoard() ? lanes() : [];
    const matching = filteredCards();
    const lane = all.find(item => item.key === state.laneFilter);
    const visible = lane ? matching.filter(card => inLane(card, lane)) : matching;
    const limit = isFullscreen() ? Infinity : state.listLimit;

    if (all.length) {
      panel.append(renderLaneTabs(all, item => matching.filter(card => inLane(card, item)).length, item => item === lane, item => {
        state.laneFilter = item === lane ? null : item.key;
        state.listLimit = LIST_LIMIT;
        render();
      }, "aria-pressed"));
    }
    if (!isFullscreen() && (state.cards.length > LIST_LIMIT || state.nextPage || state.filterQuery)) panel.append(renderSearch());
    if (state.composer && state.canWrite && isBoard()) panel.append(renderComposer(all.find(item => item.key === "system:maybe")));

    if (visible.length) panel.append(el("div", "fz-list", ...visible.slice(0, limit).map(renderRow)));
    else panel.append(el("div", "fizzy-empty", state.busy ? "Loading cards…" : state.cards.length ? "No matching cards" : "No cards yet"));

    if (visible.length > limit) {
      panel.append(el("div", "fz-more", keyed(button(`Show ${Math.min(10, visible.length - limit)} more`, { onClick: () => { state.listLimit += 10; render(); } }), "more")));
    } else {
      const more = renderMore();
      if (more) panel.append(more);
    }
    return panel;
  }

  function renderRow(card) {
    const row = el("article", "fz-result fizzy-card-item" + (card.golden ? " golden-effect" : ""));
    row.dataset.cardId = card.id;
    row.style.setProperty("--card-color", cardColor(card));
    const meta = el("div", "fz-result__meta", el("span", "fz-result__status", card.status));
    if (state.crossBoard && card.board) meta.prepend(el("span", "overflow-ellipsis", card.board.name));
    const steps = renderStepCount(card);
    if (card.golden) meta.append(goldenMark());
    if (steps) meta.append(steps);
    if (card.assignees?.length) meta.append(el("span", "fz-people__avatars", ...card.assignees.slice(0, 3).map(avatar)));
    row.append(renderOpener(card), el("span", "card__board", el("span", "card__id", String(card.number))), el("h3", "fz-result__title", card.title), meta);
    const attach = integration.select(card);
    if (attach) row.append(attach);
    return row;
  }

  // Card

  function renderOverlay(card) {
    const overlay = el("div", "fz-overlay" + (openedId === card.id ? "" : " is-entering"), renderCard(card));
    overlay.dataset.scroll = "card:" + card.id;
    overlay.addEventListener("click", event => { if (event.target === overlay) actions.closeCard(); });
    return overlay;
  }

  function renderCard(card) {
    const editor = state.canWrite && state.editors.get(card.id);
    const perma = el("section", "card-perma fz-perma" + (isParked(card) ? " fz-perma--parked" : ""));
    perma.style.setProperty("--card-color", cardColor(card));
    if (isFullscreen()) {
      perma.setAttribute("role", "dialog");
      perma.setAttribute("aria-modal", "true");
      perma.setAttribute("aria-label", `#${card.number} ${card.title}`);
    }

    const paper = el("article", "card fizzy-detail" + (card.golden ? " golden-effect" : ""));
    const header = renderCardHeader(card, { perma: true });
    const corner = el("div", "fz-corner", ...integration.links(card));
    if (isFullscreen()) corner.append(keyed(button("Close card", { icon: "close", compact: true, className: "fz-close", onClick: actions.closeCard }), "close"));
    header.append(corner);

    const content = el("div", "card__content", ...(editor ? renderEditor(card, editor) : renderReading(card)));
    if (card.steps?.length) content.append(renderSteps(card));
    const body = el("div", "card__body", content, renderStages(card));
    if (isParked(card)) body.append(el("div", "card__closed", el("span", "card__closed-title", card.status)));
    paper.append(header, body, renderCardFooter(card));

    const front = el("div", "fz-perma__card", paper);
    if (state.canWrite) front.append(renderCardButtons(card, editor));
    perma.append(front, el("aside", "fz-perma__side", integration.review(), integration.actions(card), renderComments(card)));
    return perma;
  }

  function renderReading(card) {
    const title = el("h2", "card__title fizzy-detail__title", card.title);
    if (state.canWrite) title.addEventListener("click", () => { if (getSelection().isCollapsed) actions.edit(card); });
    const text = el("div", "card__description fizzy-richtext");
    const previews = [ ...(state.previewsByCard.get(card.id) || []) ];
    const figure = name => {
      const index = previews.findIndex(preview => preview.name === name);
      return index >= 0 && renderPreview(previews.splice(index, 1)[0]);
    };
    richText.renderRichText(text, card.description_html, card.description, figure);
    text.append(...previews.filter(preview => !preview.local).map(renderPreview));
    return text.childNodes.length ? [ title, text ] : [ title ];
  }

  function renderPreview(preview) {
    const image = el("img", "fizzy-preview");
    image.alt = preview.name || "Attached image";
    image.src = preview.src;
    const figure = el("figure", "fz-figure", image, el("figcaption", null, el("span", "overflow-ellipsis", preview.name || ""), integration.image(preview)));
    image.addEventListener("error", () => image.remove());
    return figure;
  }

  function renderEditor(card, { title, body, toolbar }) {
    const file = el("input", "fizzy-file-input");
    file.type = "file";
    file.multiple = true;
    file.disabled = state.busy;
    file.setAttribute("aria-label", "Attach files to the description");
    file.addEventListener("change", () => actions.upload(card, file.files));
    const attach = button("Attach", { icon: "attachment", className: "fz-btn--quiet", disabled: state.busy, onClick: () => file.click() });
    const tools = el("div", "fz-editor-tools", toolbar, attach, file, ...integration.library(card));
    return [ el("div", "card__title fizzy-detail__title", title), el("div", "fz-editing", tools, body.field) ];
  }

  function renderSteps(card) {
    const list = el("ol", "steps fizzy-steps");
    list.setAttribute("aria-label", "Steps");
    for (const step of card.steps) {
      const checkbox = keyed(el("input"), "step:" + step.id);
      checkbox.type = "checkbox";
      checkbox.checked = Boolean(step.completed);
      checkbox.disabled = !state.canWrite;
      checkbox.dataset.stepId = step.id;
      checkbox.addEventListener("change", () => actions.toggleStep(card, step));
      list.append(el("li", "step", el("label", null, checkbox, el("span", "step__content", step.content))));
    }
    return list;
  }

  function renderStages(card) {
    const stages = el("div", "card__stages fz-stages");
    stages.setAttribute("role", "group");
    stages.setAttribute("aria-label", "Move card to column");
    stages.dataset.scroll = "stages:" + card.id;
    for (const lane of lanes()) {
      const current = inLane(card, lane);
      const stage = keyed(el("button", "card__column-name btn" + (current ? " card__column-name--current" : ""), el("span", "overflow-ellipsis", lane.label)), "stage:" + lane.key);
      stage.type = "button";
      stage.disabled = !state.canWrite || (state.busy && !current);
      stage.style.setProperty("--column-color", lane.columnId ? lane.color : "var(--color-ink)");
      stage.setAttribute("aria-pressed", String(current));
      stage.addEventListener("click", () => actions.move(card, lane.key));
      stages.append(stage);
    }
    return stages;
  }

  function renderCardFooter(card) {
    const dates = [ card.created_at && "Added " + daysAgo(card.created_at), card.last_active_at && "Updated " + daysAgo(card.last_active_at) ].filter(Boolean);
    return el("footer", "card__footer fz-card-footer", renderPeople(card) || el("span", null, "Not assigned"), dates.length > 0 && el("span", null, dates.join(" · ")));
  }

  function renderCardButtons(card, editor) {
    const row = el("div", "fz-notch");
    if (editor) {
      row.append(keyed(button(state.busy ? "Saving…" : "Save changes", { disabled: state.busy, onClick: () => actions.saveCard(card) }), "save"),
        keyed(button("Cancel", { className: "fz-notch__plain", onClick: () => actions.cancelEdit(card) }), "cancel"));
    } else {
      row.append(keyed(button("Edit", { disabled: !state.editHtmlByCard.has(card.id), onClick: () => actions.edit(card) }), "edit"));
      if (card.status !== "Done") row.append(keyed(button("Mark as Done", { disabled: state.busy, onClick: () => actions.move(card, "system:done") }), "done"));
    }
    return row;
  }

  function renderComments(card) {
    const section = el("section", "fz-comments");
    const comments = state.commentsByCard.get(card.id);
    if (!comments) {
      if (isFullscreen() && state.loadingComments === card.id) return el("section", "fz-comments fz-muted", "Loading comments…");
      section.append(keyed(button("Show comments", { icon: "comment", className: "fz-btn--quiet", disabled: state.busy, onClick: () => actions.loadComments(card) }), "comments"));
      return section;
    }

    for (const comment of comments.items) {
      const author = comment.creator || { id: "", name: "Member" };
      const text = el("div", "fizzy-richtext");
      richText.renderRichText(text, comment.body_html, comment.body);
      section.append(el("article", "fz-comment", avatar(author), el("div", "fz-comment__body", el("header", null, el("strong", null, author.name), " ", el("small", null, daysAgo(comment.created_at))), text)));
    }
    if (comments.nextPage) section.append(button("Load more comments", { className: "fz-btn--quiet", disabled: state.busy, onClick: () => actions.loadComments(card, comments.nextPage) }));
    if (!comments.items.length) section.append(el("p", "fz-muted", "No comments yet."));
    return section;
  }

  return { render, find };
}
