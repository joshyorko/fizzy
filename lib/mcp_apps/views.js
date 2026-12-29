"use strict";

// Draws the workspace from `state` with Fizzy's own card and column markup. Every change redraws, so inputs and
// editors that hold work in progress live in `state` and are put back with their focus and selection.
function createFizzyViews({ state, root, integration, richText, controls, review, actions }) {
  const LANE_WIDTH = 258;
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
    if (event.key === "Enter" && !state.busy && state.filterQuery.trim() && (!state.found || state.searchNextPage)) actions.searchBoard();
  });

  function filterBy(query) {
    search.value = query;
    filter();
  }

  function reveal(cards) {
    for (const lane of lanes()) {
      if (cards.some(card => inLane(card, lane))) state.foldedLanes.set(lane.key, false);
    }
    render();
    find("key", "card:" + cards[0].id)?.scrollIntoView({ block: "nearest", inline: "nearest" });
  }

  function filter() {
    if (state.filterQuery !== search.value) {
      state.found = null;
      state.searchNextPage = null;
      state.searchRequestVersion++;
    }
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
    if (card.column) return columnColor(card.column.color ? card.column : state.columns.find(column => column.id === card.column.id));
    return isParked(card) ? "var(--color-ink-dark)" : "var(--color-card-default)";
  }

  function isParked(card) {
    return !card.column && [ "Done", "Not Now" ].includes(card.status);
  }

  function inLane(card, lane) {
    return lane.columnId ? card.column?.id === lane.columnId : !card.column && card.status === lane.label;
  }

  function filteredCards() {
    const query = state.filterQuery.trim().toLowerCase();
    if (state.found?.query === state.filterQuery.trim()) return state.found.cards;
    return state.cards.filter(card => {
      const words = [ "#" + card.number, card.title, card.status, ...(card.tags || []), ...(card.assignees || []).map(person => person.name) ];
      return !query || words.join(" ").toLowerCase().includes(query);
    });
  }

  // Empty lanes fold into Fizzy's narrow strips. Then the parked lanes give way, and after them the furthest along,
  // until a card in what's left has room for everything Fizzy shows on it.
  function foldedLanes(all, cards) {
    const isFolded = new Map(all.map(lane => {
      const empty = !cards.some(card => inLane(card, lane));
      const keepsAddButton = lane.key === "system:maybe" && state.canWrite && !state.filterQuery.trim() && !state.listArguments.column_id;
      return [ lane.key, state.foldedLanes.get(lane.key) ?? (empty && !keepsAddButton) ];
    }));
    const width = () => all.reduce((sum, lane) => sum + (isFolded.get(lane.key) ? FOLDED_WIDTH : LANE_WIDTH + 8), 32);
    for (const key of [ "system:done", "system:not_now", ...state.columns.map(column => "column:" + column.id).reverse() ]) {
      if (width() > window.innerWidth && !state.foldedLanes.has(key)) isFolded.set(key, true);
    }
    if (state.composer) isFolded.set(state.composer, false);
    if (state.listArguments.column_id) isFolded.set("column:" + state.listArguments.column_id, false);
    return isFolded;
  }

  // Screen

  const header = el("header", "fz-header");

  function render() {
    const restore = preserve();
    renderHeader();
    const screen = [];
    root.dataset.view = state.view;
    root.dataset.open = String(isOpen());
    root.setAttribute("aria-busy", String(state.busy));
    if (search.value !== state.filterQuery) search.value = state.filterQuery;

    if (state.view === "picker") screen.push(integration.picker());
    else if (state.view === "review") screen.push(review.panel());
    else if (state.view === "loading") screen.push(el("div", "fizzy-empty", "Waiting for Fizzy…"));
    else if (!isFullscreen() && isOpen()) screen.push(renderCard(state.selectedCard));
    else screen.push(isFullscreen() && isBoard() ? renderBoard() : renderList());

    if (isFullscreen() && isOpen()) {
      for (const node of screen) node.inert = true;
      screen.push(renderOverlay(state.selectedCard));
    }
    if (!isOpen()) screen.push(integration.review(), integration.tray());

    // Keep the heading mounted. A focus refresh can arrive between pointerdown and pointerup.
    if (root.firstChild !== header) root.replaceChildren(header);
    while (root.lastChild !== header) root.lastChild.remove();
    root.append(...screen.filter(Boolean));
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
        const current = centered(node);
        const [ left, top ] = current === null ? scrolls.get(node.dataset.scroll) || [ 0, 0 ] : [ current, 0 ];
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
    const current = node.matches(".card__stages") && node.querySelector(".card__column-name--current");
    return current ? current.offsetLeft - (node.clientWidth - current.offsetWidth) / 2 : null;
  }

  function find(name, value) {
    return Array.from(root.querySelectorAll(`[data-${name}]`)).find(node => node.dataset[name] === value);
  }

  function keyed(node, key) {
    node.dataset.key = key;
    return node;
  }

  function renderHeader() {
    const wasInert = header.inert;
    header.inert = isFullscreen() && isOpen();
    const count = state.cards.length + (state.nextPage ? "+" : "");
    let title = "Fizzy";
    if (state.view === "card" && !isFullscreen() && state.selectedCard) title = null;
    else if (state.view !== "picker" && state.view !== "loading") title = isBoard() ? state.board.name : "Cards";

    if (title === null) {
      const boardName = state.selectedCard.board?.name;
      header.replaceChildren(backButton(boardName));
    } else {
      const label = integration.switcher(title) || el("span", "overflow-ellipsis", title);
      const heading = header.firstElementChild;
      const current = heading?.querySelector("fizzy-factory");
      const board = state.view === "board" && isBoard();
      const sameBoard = board && current && current.dataset.board === state.board.id;
      const sameMode = current && current.hasAttribute("data-count") !== isFullscreen();
      if (sameBoard && sameMode && !wasInert && !header.inert && heading.firstElementChild.isEqualNode(label)) {
        if (!isFullscreen() && current.dataset.count !== count) current.dataset.count = count;
        while (heading.nextSibling) heading.nextSibling.remove();
      } else {
        const titleNode = el("h1", "fz-title", label);
        if (isFullscreen()) titleNode.classList.add("divider", "divider--fade");
        if (board) {
          const factory = el("fizzy-factory");
          factory.dataset.board = state.board.id;
          if (!isFullscreen()) factory.dataset.count = count;
          titleNode.append(factory);
        } else if (state.view === "board" && !isFullscreen()) {
          titleNode.append(el("small", null, count));
        }
        header.replaceChildren(titleNode);
      }
    }

    const showsCards = state.view === "board" || state.view === "card";
    if (showsCards && isFullscreen()) header.append(renderSearch());

    const tools = el("div", "fz-tools");
    if (state.canReview && isBoard() && !isOpen() && state.view === "board") tools.append(review.trigger());
    if (showsCards && !state.canWrite) tools.append(el("span", "fz-badge", icon("lock"), "Read-only"));
    if (showsCards && !isFullscreen() && !isOpen() && state.canWrite && isBoard()) {
      tools.append(keyed(button("Add a card", { icon: "add", compact: true, onClick: () => actions.compose("system:maybe") }), "add"));
    }
    if (showsCards) {
      tools.append(keyed(button(state.busy ? "Updating…" : "Refresh", { icon: "refresh", compact: true, className: "fz-refresh", disabled: state.busy, onClick: actions.refresh }), "refresh"));
    }
    if (state.availableDisplayModes.includes(isFullscreen() ? "inline" : "fullscreen")) {
      const opensBoard = !isFullscreen() && !isOpen() && isBoard() && state.view === "board";
      const label = isFullscreen() ? "Exit fullscreen" : opensBoard ? "Open board" : "Fullscreen";
      tools.append(keyed(button(label, { icon: isFullscreen() ? "collapse" : "expand", compact: !opensBoard, onClick: actions.toggleDisplayMode }), "display"));
    }
    header.append(tools);
  }

  function backButton(boardName) {
    const back = keyed(el("button", "btn btn--back", icon("arrow-left"), el("strong", "overflow-ellipsis", "Back to " + (boardName || "cards")), isFullscreen() && keyHint("esc")), "back");
    back.type = "button";
    back.addEventListener("click", actions.closeCard);
    return back;
  }

  function renderSearch() {
    search.placeholder = isFullscreen() && !isNarrow() ? "Filter these cards… [F]" : "Filter these cards…";
    return el("label", "fz-search", search, icon("search"));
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
    const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    board.scrollTo({ left: lane.offsetLeft - (board.clientWidth - lane.clientWidth) / 2, behavior: reduced ? "instant" : behavior });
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
      const hotkey = lane.key === "system:maybe" && !isNarrow() && "c";
      list.append(el("div", "board-tools card fz-add-card", keyed(button("Add a card", { plain: true, icon: "add", className: "btn--link", hotkey, onClick: add }), "add-card:" + lane.key)));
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
      const card = filteredCards().find(item => item.id === state.draggedCardId);
      hover(Boolean(card) && !inLane(card, lane));
    });
    section.addEventListener("dragleave", event => { if (!section.contains(event.relatedTarget)) hover(false); });
    section.addEventListener("drop", event => {
      event.preventDefault();
      hover(false);
      const id = state.draggedCardId;
      state.draggedCardId = null;
      if (!id || id !== event.dataTransfer?.getData("text/fizzy-card-id")) return;
      const card = filteredCards().find(item => item.id === id);
      if (card && (!card.board || card.board.id === state.board?.id) && !inLane(card, lane)) actions.move(card, lane.key);
    });
  }

  function renderTile(card, lane, all) {
    const tile = el("article", cardClasses(card) + " fizzy-card-item");
    tile.dataset.cardId = card.id;
    if (state.highlights.has(card.id)) tile.classList.add("fz-highlight");
    tile.style.setProperty("--card-color", cardColor(card));
    tile.draggable = state.canWrite;

    const title = el("h3", "card__title overflow-line-clamp", ...titleParts(card.title));
    const body = el("div", "card__body justify-space-between", el("div", "card__content", title), renderStamp(card));
    tile.append(...[ renderOpener(card, lane, all), renderCardHeader(card), body,
      el("footer", "card__footer flex gap-half", renderMeta(card), renderCounts(card)), renderBubble(card), integration.select(card) ].filter(Boolean));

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

  function cardClasses(card) {
    return "card" + (card.golden ? " golden-effect" : "") + (isParked(card) ? " card--postponed" : "");
  }

  // The pieces below follow app/views/cards/display. Anything Fizzy didn't send is left out.

  function renderCardHeader(card, { perma } = {}) {
    const details = state.detailsByCard.get(card.id);
    const tab = el("div", "card__board", el("div", "card__id", (perma ? " " : "") + card.number));
    if (card.board?.name) tab.append(el("div", "card__board-name", el("span", "overflow-ellipsis", card.board.name)));
    const header = el("header", "card__header", tab);
    if (card.tags?.length) {
      const names = card.tags.map(tag => tag.replace(/^#/, "")).join(", ");
      const mark = icon("tag-outline");
      mark.classList.add("translucent");
      header.append(el("div", "card__tags", mark, el("span", "card__tag overflow-ellipsis", names)));
    }
    if (card.golden) header.append(el("span", "for-screen-reader", "Golden ticket"));
    if (perma) return header;

    const steps = renderStepCount(card);
    if (steps) header.append(steps);
    if (details?.attachments) {
      const clip = icon("attachment");
      clip.classList.add("card__attachments-indicator", "translucent");
      header.append(clip, el("span", "for-screen-reader", "Has attachments"));
    }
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
    const count = card.step_count ?? card.steps?.length;
    if (!count) return null;
    const done = card.completed_step_count ?? card.steps.filter(step => step.completed).length;
    return el("div", "card__steps align-center gap-half flex-item-justify-end flex-item-no-shrink", el("span", "steps__icon", icon("check")), el("strong", null, `${done}/${count}`));
  }

  function renderMeta(card, { perma } = {}) {
    const author = state.detailsByCard.get(card.id)?.creator;
    const assignees = card.assignees || [];
    const names = list => list.flatMap((person, index) => [ index > 0 && (perma ? ", " : " / "), el("strong", null, familiarName(person.name)) ]);
    const text = (name, ...content) => el("span", "card__meta-text card__meta-text--" + name, ...content);
    const meta = el("div", "card__meta", author && el("div", "card__meta-avatars card__meta-avatars--author", avatar(author)),
      text("added", "Added ", daysAgo(card.created_at)),
      text("author", author && perma && "By ", ...(author ? names([ author ]) : [])),
      text("updated", icon("refresh--meta"), perma && "Updated ", daysAgo(card.last_active_at)),
      text("assignees", assignees.length > 0 && icon("arrow-right"), perma && (assignees.length ? "Assigned to " : "Not assigned"), ...names(assignees)),
      assignees.length > 0 && el("div", "card__meta-avatars card__meta-avatars--assignees", ...assignees.map(avatar)));
    for (const name of [ "updated", "assignees" ]) meta.querySelector(".card__meta-text--" + name).classList.add("overflow-ellipsis");
    return meta;
  }

  function renderCounts(card) {
    const { boosts, comments } = state.detailsByCard.get(card.id) || {};
    if (!boosts && !comments) return null;
    const count = (name, mark, number, noun) => {
      const node = el("div", "card__" + name, mark, el("span", null, String(number)));
      node.title = number + " " + noun + (number === 1 ? "" : "s");
      return node;
    };
    return el("div", "card__counts", boosts > 0 && count("boosts", el("span", "fz-boost"), boosts, "boost"), comments > 0 && count("comments", icon("comment"), comments, "comment"));
  }

  // On the board Fizzy only stamps the cards it put away by itself.
  function renderStamp(card) {
    if (!isParked(card)) return null;
    const stamp = state.detailsByCard.get(card.id)?.stamp;
    const date = stamp && new Date(stamp.at).toLocaleDateString("en-US", { month: "short", day: "2-digit", year: "numeric", timeZone: "UTC" });
    return el("div", "card__closed" + (stamp?.system ? " card__closed--system" : ""),
      el("span", "card__closed-title", card.status), date && el("strong", "card__closed-date", date),
      stamp?.by && el("span", "card__closed-by-line", "by ", el("span", "card__closed-by", stamp.by)));
  }

  // Counts down the last quarter of the board's own auto-postpone period, like entropy_bubble_options_for.
  function renderBubble(card) {
    const days = daysUntilPostponed(card);
    if (days === null || days >= Math.round(card.board.auto_postpone_period_in_days * 0.25)) return null;
    const [ top, center, bottom ] = days < 1 ? [ "Closes", "!", "Today" ] : [ "Closes in", String(days), days === 1 ? "day" : "days" ];
    const arc = (path, words) => `<svg viewBox="0 0 200 100"><path id="${path.id}" fill="transparent" d="${path.d}"/><text text-anchor="middle" fill="currentColor"><textPath href="#${path.id}" startOffset="50%" dominant-baseline="middle">${words}</textPath></text></svg>`;
    const bubble = el("div", "bubble");
    bubble.innerHTML = arc({ id: "bubble-top-" + card.number, d: "M 20,100 A 80,80 0 0,1 180,100" }, top) +
      `<span class="bubble__number">${center}</span>` + arc({ id: "bubble-bottom-" + card.number, d: "M 20,0 A 80,80 0 0,0 180,0" }, bottom);
    return bubble;
  }

  function daysUntilPostponed(card) {
    const period = card.board?.auto_postpone_period_in_days;
    if (!period || !card.last_active_at || isParked(card)) return null;
    return daysBetween(Date.now(), new Date(card.last_active_at).getTime() + period * 86400000);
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
    if (!state.nextPage && !state.filterQuery.trim()) return null;
    const row = el("div", "fz-more");
    if (state.filterQuery.trim()) {
      if (state.found?.query === state.filterQuery.trim()) {
        if (!state.searchNextPage) return null;
        row.append(keyed(button("Search more results", { icon: "search", disabled: state.busy, onClick: actions.searchBoard }), "more"));
      } else {
        row.append(el("span", null, "Filtering the cards loaded so far."), keyed(button("Search the whole board", { icon: "search", disabled: state.busy, onClick: actions.searchBoard }), "more"));
      }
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
    if (state.highlights.has(card.id)) row.classList.add("fz-highlight");
    row.style.setProperty("--card-color", cardColor(card));
    const meta = el("div", "fz-result__meta", el("span", "fz-result__status", card.status));
    if (state.crossBoard && card.board) meta.prepend(el("span", "overflow-ellipsis", card.board.name));
    const steps = renderStepCount(card);
    if (card.golden) meta.append(goldenMark());
    if (steps) meta.append(steps);
    if (card.assignees?.length) meta.append(el("span", "fz-people", ...card.assignees.slice(0, 3).map(avatar)));
    row.append(renderOpener(card), el("span", "card__board", el("span", "card__id", String(card.number))), el("h3", "fz-result__title", ...titleParts(card.title)), meta);
    const attach = integration.select(card);
    if (attach) row.append(attach);
    return row;
  }

  // Card

  // Fullscreen shows a card the way Fizzy does, on its own page. The board waits underneath.
  function renderOverlay(card) {
    const overlay = el("div", "fz-overlay" + (openedId === card.id ? "" : " is-entering"), backButton(state.crossBoard ? null : card.board?.name), renderCard(card));
    overlay.dataset.scroll = "card:" + card.id;
    overlay.setAttribute("role", "dialog");
    overlay.setAttribute("aria-modal", "true");
    overlay.setAttribute("aria-label", `#${card.number} ${card.title}`);
    return overlay;
  }

  function renderCard(card) {
    const editor = state.canWrite && state.editors.get(card.id);
    const content = el("div", "card__content", ...(editor ? renderEditor(card, editor) : renderReading(card)));
    if (card.steps?.length) content.append(renderSteps(card));

    const cover = state.coversByCard.get(card.id);
    const footer = el("footer", "card__footer flex gap-half", renderMeta(card, { perma: true }));
    if (cover) footer.append(el("div", "card__background", Object.assign(el("img"), { src: cover.src, alt: "" })));
    const paper = el("article", cardClasses(card) + " fizzy-detail", renderCardHeader(card, { perma: true }),
      el("div", "card__body justify-space-between", content, renderStages(card), renderStamp(card)), footer);

    const perma = el("section", "card-perma", el("div", "card-perma__bg", paper, renderBubble(card)), state.canWrite && renderCardButtons(card, editor), renderClosure(card));
    const view = el("div", "fz-card-view", integration.actions(card), integration.review(), perma,
      state.canWrite && controls.forCard(card, review.forCard(card)), renderComments(card));
    view.style.setProperty("--card-color", isParked(card) ? "var(--color-card-complete)" : cardColor(card));
    return view;
  }

  function renderClosure(card) {
    const days = daysUntilPostponed(card);
    const stamp = state.detailsByCard.get(card.id)?.stamp;
    if (card.status === "Done" && !card.column && stamp?.by) return el("div", "card-perma__closure-message", `Completed by ${stamp.by} on ${new Date(stamp.at).toLocaleDateString(undefined, { month: "short", day: "numeric" })}.`);
    if (days === null) return null;
    const when = days < 1 ? "today" : days === 1 ? "tomorrow" : `in ${days} days`;
    return el("div", "card-perma__closure-message", `Moves to “Not Now” ${when} if there’s no activity.`);
  }

  function renderReading(card) {
    const title = el("h2", "card__title fizzy-detail__title", ...titleParts(card.title));
    if (state.canWrite) title.addEventListener("click", () => { if (getSelection().isCollapsed) actions.edit(card); });
    const text = el("div", "card__description fizzy-richtext lexxy-content");
    const previews = [ ...(state.previewsByCard.get(card.id) || []) ];
    const figure = ({ name, size }) => {
      const index = previews.findIndex(preview => preview.name === name);
      return index >= 0 && renderPreview(previews.splice(index, 1)[0], size);
    };
    richText.renderRichText(text, card.description_html, card.description, figure);
    text.append(...previews.filter(preview => !preview.local).map(preview => renderPreview(preview)));
    return text.childNodes.length ? [ title, text ] : [ title ];
  }

  function renderPreview(preview, size) {
    const image = el("img", "fizzy-preview");
    image.alt = preview.name || "Attached image";
    image.src = preview.src;
    image.addEventListener("error", () => image.remove());
    return el("figure", "attachment attachment--preview", image,
      el("figcaption", "attachment__caption", el("span", "attachment__name", preview.name || ""), size && el("span", null, "·"), size && el("span", "attachment__size", size), integration.image(preview)));
  }

  function renderEditor(card, { title, body, toolbar, conflict }) {
    const file = el("input", "fizzy-file-input");
    file.type = "file";
    file.multiple = true;
    file.disabled = state.busy;
    file.setAttribute("aria-label", "Attach files to the description");
    file.addEventListener("change", () => actions.upload(card, file.files));
    const attach = button("Attach", { icon: "attachment", className: "fz-btn--quiet", disabled: state.busy, onClick: () => file.click() });
    const tools = el("div", "fz-editor-tools", toolbar, attach, file, ...integration.library(card));
    const latest = conflict && el("section", "fz-conflict", el("strong", null, "Latest saved version"),
      el("p", null, conflict.title), el("p", null, conflict.description), el("p", null, "Check the saved text before replacing it with your draft."));
    return [ latest, el("div", "card__title fizzy-detail__title", title), el("div", "fz-editing", tools, body.field) ];
  }

  function renderSteps(card) {
    const list = el("ol", "steps txt-small fizzy-steps");
    list.setAttribute("aria-label", "Steps");
    for (const step of card.steps) {
      const checkbox = keyed(el("input", "checkbox"), "step:" + step.id);
      checkbox.type = "checkbox";
      checkbox.checked = Boolean(step.completed);
      checkbox.disabled = !state.canWrite;
      checkbox.dataset.stepId = step.id;
      checkbox.addEventListener("change", () => actions.toggleStep(card, step));
      const label = el("label", "step__content", step.content);
      label.htmlFor = checkbox.id = "step-" + step.id;
      list.append(el("li", "step", checkbox, label));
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
      stage.style.setProperty("--column-color", lane.columnId ? lane.color : lane.key === "system:maybe" ? "var(--color-card-default)" : "var(--color-card-complete)");
      stage.setAttribute("aria-pressed", String(current));
      stage.addEventListener("click", () => actions.move(card, lane.key));
      stages.append(stage);
    }
    return stages;
  }

  function renderCardButtons(card, editor) {
    const row = el("div", "card-perma__notch card-perma__notch--bottom");
    if (editor) {
      const label = editor.conflict ? "Save my edits" : "Save changes";
      row.append(keyed(button(state.busy ? "Saving…" : label, { plain: true, disabled: state.busy, onClick: () => actions.saveCard(card) }), "save"),
        keyed(button("Cancel", { plain: true, className: "btn--reversed", onClick: () => actions.cancelEdit(card) }), "cancel"));
    } else {
      row.append(keyed(button("Edit", { plain: true, hotkey: isFullscreen() && "e", disabled: !state.editHtmlByCard.has(card.id), onClick: () => actions.edit(card) }), "edit"));
      const closeLabel = review.pending(card) ? "Close without review" : "Mark as Done";
      if (card.status !== "Done") row.append(keyed(button(closeLabel, { plain: true, hotkey: isFullscreen() && "d", disabled: state.busy, onClick: () => actions.move(card, "system:done") }), "done"));
    }
    return row;
  }

  function renderComments(card) {
    const section = el("section", "comments" + (state.showsHistory ? " comments--system-expanded" : ""));
    const comments = state.commentsByCard.get(card.id);
    if (!comments) {
      if (isFullscreen() && state.loadingComments === card.id) section.append(el("p", "fz-muted", "Loading comments…"));
      else section.append(keyed(button("Show comments", { icon: "comment", className: "fz-btn--quiet", disabled: state.busy, onClick: () => actions.loadComments(card) }), "comments"));
      return section;
    }

    section.append(...comments.items.map(renderComment));
    if (comments.nextPage) section.append(button("Load more comments", { className: "fz-btn--quiet", disabled: state.busy, onClick: () => actions.loadComments(card, comments.nextPage) }));
    if (!comments.items.length) section.append(el("p", "fz-muted", "No comments yet."));
    return section;
  }

  // Fizzy writes its own history as comments by "System", and shows the latest one until you ask for the rest.
  function renderComment(comment) {
    const author = comment.creator || { id: "", name: "Member" };
    const isSystem = author.name === "System";
    const text = el("div", "comment__body fizzy-richtext lexxy-content");
    richText.renderRichText(text, comment.body_html, comment.body);

    const written = new Date(comment.created_at);
    const day = daysBetween(written, Date.now()) <= 1 ? daysAgo(written) : written.toLocaleDateString(undefined, { weekday: "long", month: "long", day: "numeric" });
    const time = el("span", "comment__permalink-title", day, ", ", written.toLocaleTimeString(undefined, { timeStyle: "short" }));
    const heading = el("div", "comment__author flex align-center gap-half", el("h3", "font-weight-normal txt-normal flex-item-justify-start min-width overflow-ellipsis", el("strong", null, author.name), " ", time));
    if (isSystem) {
      const history = button("Full history", { plain: true, className: "comment__history borderless txt-x-small", onClick: () => {
        state.showsHistory = !state.showsHistory;
        render();
      } });
      history.setAttribute("aria-expanded", String(state.showsHistory));
      heading.append(history);
    }
    return el("div", isSystem ? "comment-by-system" : "fz-comment", el("article", "comment align-start full-width", el("figure", "comment__avatar flex-item-no-shrink", avatar(author)), el("div", "comment__content flex flex-column flex-item-grow full-width", heading, text)));
  }

  return { render, find, filteredCards, filterBy, reveal };
}
