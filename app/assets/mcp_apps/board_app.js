(() => {
  "use strict";

  const PROTOCOL_VERSION = "2026-01-26";
  const ALLOWED_TAGS = new Set([
    "P", "BR", "STRONG", "B", "EM", "I", "U", "S", "DEL",
    "CODE", "PRE", "UL", "OL", "LI", "BLOCKQUOTE",
    "H1", "H2", "H3", "H4", "H5", "H6", "DIV", "SPAN", "A", "HR"
  ]);
  const DROP_SUBTREE_TAGS = new Set([
    "SCRIPT", "STYLE", "IFRAME", "OBJECT", "EMBED", "SVG", "MATH",
    "FORM", "INPUT", "BUTTON", "TEXTAREA", "SELECT", "LINK", "META", "BASE", "TEMPLATE"
  ]);
  const ALLOWED_LINK_SCHEMES = new Set([ "http:", "https:", "mailto:" ]);
  const SYSTEM_COLUMNS = [
    { key: "maybe", label: "Maybe?" },
    { key: "not_now", label: "Not Now" },
    { key: "done", label: "Done" }
  ];

  const root = document.getElementById("app");
  let nextRpcId = 1;
  let trustedOrigin = null;
  const pendingRequests = new Map();

  const state = {
    initialized: false,
    canWrite: false,
    displayMode: "inline",
    availableDisplayModes: [ "inline" ],
    accountId: null,
    board: null,
    columns: [],
    cards: [],
    nextPage: null,
    selectedCard: null,
    commentsByCard: new Map(),
    descriptionDraftByCard: new Map(),
    createDraftsByColumn: new Map(),
    editHtmlByCard: new Map(),
    previewsByCard: new Map(),
    view: "loading",
    filterQuery: "",
    filterStatus: "all",
    busy: false,
    pendingCalls: 0,
    contextVersion: 0,
    selectionVersion: 0,
    listRequestVersion: 0,
    columnsRequestVersion: 0,
    banner: null
  };

  const integration = createFizzyIntegration({ state, root, el, render, sendRequest, callTool, applyToolResult, clearAccountData, setAccountId, openCard });

  function postToHost(message) {
    if (!window.parent || window.parent === window) return;
    const targetOrigin = trustedOrigin && trustedOrigin !== "null" ? trustedOrigin : "*";
    window.parent.postMessage(message, targetOrigin);
  }

  function sendRequest(method, params) {
    const id = nextRpcId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        pendingRequests.delete(id);
        reject(new Error(`Timed out waiting for ${method}`));
      }, 15000);
      pendingRequests.set(id, { resolve, reject, timer });
      postToHost({ jsonrpc: "2.0", id, method, params: params || {} });
    });
  }

  function sendNotification(method, params) {
    postToHost({ jsonrpc: "2.0", method, params: params || {} });
  }

  function applyHostContext(context) {
    if (!context || typeof context !== "object") return;
    integration.context(context);

    if (context.theme === "dark" || context.theme === "light") {
      document.documentElement.dataset.theme = context.theme;
    }

    if (context.displayMode) {
      state.displayMode = context.displayMode;
      document.documentElement.dataset.displayMode = context.displayMode;
    }

    if (Array.isArray(context.availableDisplayModes)) {
      state.availableDisplayModes = context.availableDisplayModes.filter((mode) => typeof mode === "string");
    }

    const cssVars = context.styles && context.styles.variables;
    if (cssVars && typeof cssVars === "object") {
      Object.entries(cssVars).forEach(([ key, value ]) => {
        if (typeof key === "string" && key.startsWith("--") && typeof value === "string") {
          document.documentElement.style.setProperty(key, value);
        }
      });
    }
  }

  function safeUrl(href) {
    if (typeof href !== "string" || !href.trim()) return null;
    try {
      const parsed = new URL(href.trim());
      if (ALLOWED_LINK_SCHEMES.has(parsed.protocol)) {
        return parsed.href;
      }
      return null;
    } catch (_error) {
      return null;
    }
  }

  function sanitizeNode(node, doc) {
    if (node.nodeType === Node.TEXT_NODE) {
      return doc.createTextNode(node.nodeValue || "");
    }

    if (node.nodeType !== Node.ELEMENT_NODE) {
      return null;
    }

    const tag = node.tagName.toUpperCase();
    if (DROP_SUBTREE_TAGS.has(tag)) {
      return null;
    }

    if (!ALLOWED_TAGS.has(tag)) {
      const fragment = doc.createDocumentFragment();
      Array.from(node.childNodes).forEach((child) => {
        const clean = sanitizeNode(child, doc);
        if (clean) fragment.appendChild(clean);
      });
      return fragment;
    }

    if (tag === "A") {
      const cleanedHref = safeUrl(node.getAttribute("href"));
      const anchorOrSpan = cleanedHref ? doc.createElement("a") : doc.createElement("span");
      if (cleanedHref) {
        anchorOrSpan.setAttribute("href", cleanedHref);
        anchorOrSpan.setAttribute("target", "_blank");
        anchorOrSpan.setAttribute("rel", "noopener noreferrer");
      }
      Array.from(node.childNodes).forEach((child) => {
        const clean = sanitizeNode(child, doc);
        if (clean) anchorOrSpan.appendChild(clean);
      });
      return anchorOrSpan;
    }

    const el = doc.createElement(tag.toLowerCase());
    Array.from(node.childNodes).forEach((child) => {
      const clean = sanitizeNode(child, doc);
      if (clean) el.appendChild(clean);
    });
    return el;
  }

  function renderSanitizedHtml(container, html, fallbackText) {
    container.textContent = "";
    if (typeof html === "string" && html.trim()) {
      const parser = new DOMParser();
      const parsed = parser.parseFromString(html, "text/html");
      const fragment = document.createDocumentFragment();
      Array.from(parsed.body.childNodes).forEach((child) => {
        const clean = sanitizeNode(child, document);
        if (clean) fragment.appendChild(clean);
      });
      if (fragment.childNodes.length > 0) {
        container.appendChild(fragment);
        return;
      }
    }

    if (fallbackText) {
      const p = document.createElement("p");
      p.textContent = fallbackText;
      container.appendChild(p);
    }
  }

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined && text !== null) node.textContent = String(text);
    return node;
  }

  function cardAccentColor(card) {
    const raw = card && card.column && card.column.color;
    if (typeof raw === "string" && /^var\(--color-card-(?:default|[1-8])\)$/.test(raw)) {
      return raw;
    }
    return "var(--color-card-default)";
  }

  function parseToolPayload(toolResult) {
    if (!toolResult || typeof toolResult !== "object") return null;

    const responseAccountId = toolResult._meta && toolResult._meta["fizzy/context"] && toolResult._meta["fizzy/context"].account_id;
    if (responseAccountId) setAccountId(responseAccountId);

    if (toolResult._meta && toolResult._meta["fizzy/capabilities"]) {
      state.canWrite = Boolean(toolResult._meta["fizzy/capabilities"].write);
    }

    if (toolResult.isError) {
      const errText = toolResult.content && toolResult.content[0] && toolResult.content[0].text;
      state.banner = { kind: "error", text: errText || "Tool request failed" };
      render();
      return null;
    }

    if (toolResult.structuredContent && typeof toolResult.structuredContent === "object") {
      const payload = toolResult.structuredContent;
      const editHtml = toolResult._meta && toolResult._meta["fizzy/editHtml"];
      if (payload.card && typeof editHtml === "string") state.editHtmlByCard.set(payload.card.id, editHtml);
      if (payload.card && typeof payload.text === "string") {
        const previews = toolResult._meta && toolResult._meta["fizzy/previews"];
        state.previewsByCard.set(payload.card.id, Array.isArray(previews) ? previews.slice(0, 3) : []);
      }
      return payload;
    }

    const text = toolResult.content && toolResult.content[0] && toolResult.content[0].text;
    if (typeof text === "string") {
      try {
        return JSON.parse(text);
      } catch (_error) {
        return null;
      }
    }

    return null;
  }

  function clearAccountData() {
    integration.reset();
    state.contextVersion += 1;
    state.draggedCardId = null;
    state.uploadPreview = null;
    state.filterStatus = "all";
    state.filterQuery = "";
    state.banner = null;
    state.canWrite = false;
    state.board = null;
    state.columns = [];
    state.cards = [];
    state.nextPage = null;
    state.selectedCard = null;
    state.commentsByCard.clear();
    state.descriptionDraftByCard.clear();
    state.createDraftsByColumn.clear();
    state.editHtmlByCard.clear();
    state.previewsByCard.clear();
    state.view = "loading";
  }

  function setAccountId(accountId) {
    const nextAccountId = String(accountId);
    if (state.accountId && nextAccountId !== state.accountId) clearAccountData();
    state.accountId = nextAccountId;
  }

  function upsertCardInList(updatedCard) {
    if (!updatedCard || !updatedCard.id) return;
    const index = state.cards.findIndex((item) => item.id === updatedCard.id);
    if (index >= 0) {
      state.cards[index] = updatedCard;
    } else if (state.cards.length > 0) {
      state.cards.unshift(updatedCard);
    }
  }

  async function callTool(name, args) {
    const contextVersion = state.contextVersion;
    state.pendingCalls += 1;
    state.busy = true;
    state.banner = null;
    render();
    try {
      const result = await sendRequest("tools/call", { name, arguments: args || {} });
      if (contextVersion !== state.contextVersion) return null;
      return parseToolPayload(result);
    } catch (error) {
      state.banner = { kind: "error", text: error.message || "Request failed" };
      return null;
    } finally {
      state.pendingCalls = Math.max(0, state.pendingCalls - 1);
      state.busy = state.pendingCalls > 0;
      render();
    }
  }

  async function ensureColumnsForBoard(boardId) {
    if (!boardId) return;
    if (state.board && state.board.id === boardId && state.columns.length > 0) return;

    const args = { board_id: boardId };
    if (state.accountId) args.account_id = state.accountId;

    const requestVersion = ++state.columnsRequestVersion;
    const contextVersion = state.contextVersion;
    const payload = await callTool("column_list", args);
    if (contextVersion === state.contextVersion && requestVersion === state.columnsRequestVersion && state.board?.id === boardId && payload && Array.isArray(payload.columns)) {
      state.columns = payload.columns;
    }
  }

  async function loadBoardCards(boardId, page) {
    const requestVersion = ++state.listRequestVersion;
    const contextVersion = state.contextVersion;
    const args = { page: page || 1 };
    if (state.accountId) args.account_id = state.accountId;
    if (boardId) args.board_id = boardId;

    const payload = await callTool("card_list", args);
    if (contextVersion === state.contextVersion && requestVersion === state.listRequestVersion && (!boardId || state.board?.id === boardId) && payload && Array.isArray(payload.cards)) {
      if ((page || 1) > 1) {
        const seen = new Set(state.cards.map((card) => card.id));
        payload.cards.forEach((card) => {
          if (!seen.has(card.id)) state.cards.push(card);
        });
      } else {
        state.cards = payload.cards;
      }
      state.nextPage = payload.next_page || null;
      render();
    }
  }

  async function openCard(card) {
    const contextVersion = state.contextVersion;
    const selectionVersion = ++state.selectionVersion;
    state.selectedCard = card;
    state.view = state.displayMode === "fullscreen" && state.cards.length > 0 ? "board" : "card";
    render();

    const args = { card_id: card.id };
    if (state.accountId) args.account_id = state.accountId;

    const payload = await callTool("card_show", args);
    if (contextVersion === state.contextVersion && selectionVersion === state.selectionVersion && payload && payload.card) {
      if (payload.metadata && payload.metadata.account_id) {
        setAccountId(payload.metadata.account_id);
      }
      state.selectedCard = payload.card;
      if (payload.card.board) {
        if (state.board && state.board.id !== payload.card.board.id) state.columns = [];
        state.board = payload.card.board;
      }
      upsertCardInList(payload.card);
      if (payload.card.board && payload.card.board.id) {
        await ensureColumnsForBoard(payload.card.board.id);
      }
      render();
    }
  }

  async function handleMoveCard(card, moveValue) {
    if (state.busy || !state.canWrite || !card || !moveValue) return;
    const contextVersion = state.contextVersion;
    const args = { card_id: card.id };
    if (state.accountId) args.account_id = state.accountId;

    if (moveValue.startsWith("column:")) {
      args.column_id = moveValue.slice("column:".length);
    } else if (moveValue.startsWith("system:")) {
      args.target = moveValue.slice("system:".length);
    } else {
      return;
    }
    if (moveValue === `column:${card.column?.id}` || moveValue === `system:${SYSTEM_COLUMNS.find((system) => system.label === card.status)?.key}`) return;

    const original = { column: card.column, status: card.status };
    const destinationColumn = state.columns.find((column) => `column:${column.id}` === moveValue);
    const destinationSystem = SYSTEM_COLUMNS.find((system) => `system:${system.key}` === moveValue);
    if (!destinationColumn && !destinationSystem) return;
    const optimistic = { ...card, column: destinationColumn || null, status: destinationColumn ? destinationColumn.name : destinationSystem.label };
    upsertCardInList(optimistic);
    if (state.selectedCard && state.selectedCard.id === card.id) state.selectedCard = optimistic;
    render();
    const payload = await callTool("move_card", args);
    if (contextVersion !== state.contextVersion) return;
    if (payload && payload.card) {
      if (state.selectedCard && state.selectedCard.id === card.id) state.selectedCard = payload.card;
      upsertCardInList(payload.card);
      state.banner = { kind: "ok", text: `Moved #${payload.card.number} to ${payload.card.status}` };
      render();
    } else {
      const restored = { ...card, ...original };
      upsertCardInList(restored);
      if (state.selectedCard && state.selectedCard.id === card.id) state.selectedCard = restored;
      render();
    }
  }

  async function handleCreateCard(title, description, columnId) {
    if (!state.canWrite || !state.board || !title.trim()) return;
    const payload = await callTool("card_create", {
      account_id: state.accountId,
      board_id: state.board.id,
      title: title.trim(),
      description: description || "",
      ...(columnId ? { column_id: columnId } : {})
    });
    if (payload && payload.card) {
      state.cards.unshift(payload.card);
      state.selectedCard = payload.card;
      state.banner = { kind: "ok", text: `Created #${payload.card.number}` };
      render();
    }
  }

  async function handleSaveDescription(card, html) {
    if (!state.canWrite || !card) return;
    const payload = await callTool("card_update", { account_id: state.accountId, card_id: card.id, description: html });
    if (payload && payload.card) {
      state.descriptionDraftByCard.delete(card.id);
      state.editHtmlByCard.set(card.id, html);
      state.uploadPreview = null;
      state.selectedCard = payload.card;
      upsertCardInList(payload.card);
      state.banner = { kind: "ok", text: "Description saved" };
      render();
    }
  }

  async function handleUploadAttachment(file, textarea) {
    if (!state.canWrite || !state.board || !file) return;
    const accountId = state.accountId;
    const boardId = state.board.id;
    const cardId = state.selectedCard && state.selectedCard.id;
    if (cardId) state.descriptionDraftByCard.set(cardId, textarea.value);
    if (file.size > 10 * 1024 * 1024) {
      state.banner = { kind: "error", text: "Attachments are limited to 10 MB." };
      render();
      return;
    }
    const previewable = /^image\/(?:png|jpeg|webp|gif)$/.test(file.type) && file.size <= 2 * 1024 * 1024;
    try {
      const bytes = new Uint8Array(await file.arrayBuffer());
      let binary = "";
      for (let offset = 0; offset < bytes.length; offset += 0x8000) {
        binary += String.fromCharCode(...bytes.subarray(offset, offset + 0x8000));
      }
      if (!state.canWrite || state.accountId !== accountId || state.board?.id !== boardId || state.selectedCard?.id !== cardId) return;
      const encoded = btoa(binary);
      state.uploadPreview = null;
      const uploaded = await callTool("attachment_create", {
        account_id: accountId,
        board_id: boardId,
        filename: file.name,
        content_type: file.type || "application/octet-stream",
        content_base64: encoded
      });
      if (uploaded && uploaded.embed && state.accountId === accountId && state.board && state.board.id === boardId && cardId) {
        if (previewable) state.uploadPreview = { cardId, src: `data:${file.type};base64,${encoded}` };
        const currentDraft = state.descriptionDraftByCard.get(cardId) || "";
        state.descriptionDraftByCard.set(cardId, `${currentDraft}\n${uploaded.embed}`);
        state.banner = { kind: "ok", text: "Attachment uploaded and added to the draft." };
        render();
      }
    } catch {
      if (state.accountId !== accountId) return;
      state.banner = { kind: "error", text: "Could not read that file. Attach it in the conversation instead." };
      render();
    }
  }

  function renderCreateForm(columnId) {
    const draftKey = state.board.id + ":" + (columnId || "board");
    const draft = state.createDraftsByColumn.get(draftKey) || { title: "", description: "" };
    const form = el("div", "fizzy-create-form");
    const title = el("input", "fizzy-search");
    title.type = "text";
    title.placeholder = "New card title";
    title.setAttribute("aria-label", "New card title");
    title.value = draft.title;
    title.disabled = !state.canWrite || state.busy;
    const description = el("textarea", "fizzy-editor");
    description.placeholder = "Description (HTML accepted; Action Text attachments are preserved)";
    description.setAttribute("aria-label", "New card description");
    description.value = draft.description;
    description.disabled = !state.canWrite || state.busy;
    const create = el("button", "fizzy-btn fizzy-btn--primary", "Add card");
    create.type = "button";
    create.disabled = !state.canWrite || state.busy;
    form.append(title, description, create);
    const retainDraft = () => state.createDraftsByColumn.set(draftKey, { title: title.value, description: description.value });
    title.addEventListener("input", retainDraft);
    description.addEventListener("input", retainDraft);
    create.addEventListener("click", async () => {
      await handleCreateCard(title.value, description.value, columnId);
      if (state.banner && state.banner.kind === "ok") {
        state.createDraftsByColumn.delete(draftKey);
        render();
      }
    });
    title.addEventListener("keydown", (event) => {
      if (event.key === "Enter" && !event.isComposing) create.click();
    });
    return form;
  }

  function renderKanban() {
    const board = el("section", "fizzy-kanban");
    const toolbar = el("div", "fizzy-toolbar fizzy-board-toolbar");
    const search = el("input", "fizzy-search");
    search.type = "search";
    search.placeholder = "Filter cards by title, number, tag, or assignee";
    search.setAttribute("aria-label", "Filter cards");
    search.value = state.filterQuery;
    search.addEventListener("input", () => {
      const cursor = search.selectionStart;
      state.filterQuery = search.value;
      render();
      const nextSearch = root.querySelector(".fizzy-board-toolbar input");
      nextSearch?.focus();
      if (cursor !== null) nextSearch?.setSelectionRange(cursor, cursor);
    });
    toolbar.appendChild(search);
    const filters = el("div", "fizzy-pills");
    [ "all", ...availableStatuses() ].forEach((status) => {
      const count = status === "all" ? state.cards.length : state.cards.filter((card) => card.status === status).length;
      const label = status === "all" ? "All" : status;
      const filter = el("button", "fizzy-pill", `${label} (${count})`);
      filter.type = "button";
      filter.setAttribute("aria-pressed", String(state.filterStatus === status));
      filter.addEventListener("click", () => {
        state.filterStatus = status;
        render();
      });
      filters.appendChild(filter);
    });
    toolbar.appendChild(filters);
    board.appendChild(toolbar);
    const visible = filteredCards();
    const columns = state.columns;
    const lanes = [
      ...columns.map((column) => ({ key: `column:${column.id}`, label: column.name, column })),
      ...SYSTEM_COLUMNS.map((system) => ({ key: `system:${system.key}`, label: system.label, system }))
    ];
    const cardsInLane = (card, lane) => lane.column ? card.column?.id === lane.column.id : !card.column && card.status === lane.system.label;
    lanes.forEach((laneData) => {
      const { column, label, key } = laneData;
      const lane = el("section", "fizzy-lane");
      lane.dataset.destination = key;
      if (column) lane.dataset.columnId = column.id;
      lane.setAttribute("aria-label", `${label} column`);
      lane.addEventListener("dragover", (event) => event.preventDefault());
      lane.addEventListener("drop", (event) => {
        event.preventDefault();
        const id = state.draggedCardId;
        state.draggedCardId = null;
        if (!id || id !== event.dataTransfer?.getData("text/fizzy-card-id")) return;
        const card = state.cards.find((item) => item.id === id);
        if (card && (!card.board || card.board.id === state.board?.id) && !cardsInLane(card, laneData)) handleMoveCard(card, key);
      });
      lane.appendChild(el("h2", "fizzy-lane__title", `${label} · ${visible.filter((card) => cardsInLane(card, laneData)).length}`));
      if (state.canWrite && (column || key === "system:maybe")) lane.appendChild(renderCreateForm(column?.id));
      visible.filter((card) => cardsInLane(card, laneData)).forEach((card) => {
        const item = el("button", "fizzy-card-item");
        item.type = "button";
        item.draggable = state.canWrite;
        item.dataset.cardId = card.id;
        item.style.setProperty("--card-accent", cardAccentColor(card));
        item.append(el("span", "fizzy-card-title", card.title), el("span", "fizzy-card-number", `#${card.number}`));
        item.addEventListener("dragstart", (event) => {
          if (!state.canWrite || state.busy) return event.preventDefault();
          state.draggedCardId = card.id;
          event.dataTransfer.setData("text/fizzy-card-id", card.id);
        });
        item.addEventListener("dragend", () => { state.draggedCardId = null; });
        item.addEventListener("keydown", (event) => {
          if (!state.canWrite || (event.key !== "ArrowLeft" && event.key !== "ArrowRight")) return;
          const currentIndex = lanes.findIndex((candidate) => cardsInLane(card, candidate));
          const destination = lanes[currentIndex + (event.key === "ArrowLeft" ? -1 : 1)];
          if (destination) {
            event.preventDefault();
            handleMoveCard(card, destination.key);
          }
        });
        item.addEventListener("click", () => openCard(card));
        lane.appendChild(item);
        integration.select(lane, card);
      });
      const fallback = el("select", "fizzy-select");
      fallback.setAttribute("aria-label", `Move a card into ${label}`);
      fallback.disabled = !state.canWrite || state.busy;
      const prompt = document.createElement("option");
      prompt.value = "";
      prompt.textContent = "Move card here…";
      fallback.appendChild(prompt);
      visible.forEach((card) => {
        const option = document.createElement("option");
        option.value = card.id;
        option.textContent = `#${card.number} ${card.title}`;
        fallback.appendChild(option);
      });
      fallback.addEventListener("change", () => {
        const card = state.cards.find((item) => item.id === fallback.value);
        if (card) handleMoveCard(card, key);
      });
      lane.appendChild(fallback);
      board.appendChild(lane);
    });
    if (state.nextPage) {
      const more = el("button", "fizzy-btn", "Load more cards");
      more.type = "button";
      more.disabled = state.busy;
      more.addEventListener("click", () => loadBoardCards(state.board && state.board.id, state.nextPage));
      board.appendChild(more);
    }
    return board;
  }

  async function handleToggleStep(card, step) {
    if (!state.canWrite || !card || !step) return;
    const args = {
      card_id: card.id,
      step_id: step.id,
      completed: !step.completed
    };
    if (state.accountId) args.account_id = state.accountId;

    const payload = await callTool("step_update", args);
    if (payload && payload.card) {
      if (state.selectedCard && state.selectedCard.id === card.id) state.selectedCard = payload.card;
      upsertCardInList(payload.card);
      state.banner = {
        kind: "ok",
        text: payload.step && payload.step.completed ? "Step completed" : "Step reopened"
      };
      render();
    }
  }

  async function handleLoadComments(card) {
    if (!card) return;
    const args = { card_id: card.id };
    if (state.accountId) args.account_id = state.accountId;

    const payload = await callTool("comment_list", args);
    if (payload && Array.isArray(payload.comments)) {
      state.commentsByCard.set(card.id, payload.comments);
      render();
    }
  }

  async function handleToggleDisplayMode() {
    const targetMode = state.displayMode === "fullscreen" ? "inline" : "fullscreen";
    if (!state.availableDisplayModes.includes(targetMode)) return;

    try {
      const response = await sendRequest("ui/request-display-mode", { mode: targetMode });
      if (response && typeof response.mode === "string") {
        state.displayMode = response.mode;
        document.documentElement.dataset.displayMode = response.mode;
        render();
      }
    } catch (error) {
      state.banner = { kind: "error", text: error.message || "Could not change display mode" };
      render();
    }
  }

  async function handleRefresh() {
    if (state.view === "card" && state.selectedCard) {
      await openCard(state.selectedCard);
    } else if (state.board) {
      await loadBoardCards(state.board.id, 1);
    } else if (state.accountId) {
      await loadBoardCards(null, 1);
    }
  }

  async function applyToolResult(toolResult) {
    const payload = parseToolPayload(toolResult);
    if (!payload) return;

    if (Array.isArray(payload.accounts) && payload.values) return integration.launch(payload);
    if (payload.metadata && payload.metadata.account_id) setAccountId(payload.metadata.account_id);

    if (payload.card) {
      state.selectedCard = payload.card;
      upsertCardInList(payload.card);
      if (payload.card.board) {
        if (state.board && state.board.id !== payload.card.board.id) state.columns = [];
        state.board = payload.card.board;
      }
      state.view = "card";
      render();
      if (payload.card.board && payload.card.board.id) {
        await ensureColumnsForBoard(payload.card.board.id);
        render();
      }
    } else if (payload.board && Array.isArray(payload.columns)) {
      if (state.board?.id !== payload.board.id) {
        state.contextVersion++;
        state.cards = [];
        state.nextPage = null;
      }
      state.board = payload.board;
      state.columns = payload.columns;
      state.selectedCard = null;
      state.view = "board";
      render();
      await loadBoardCards(payload.board.id, 1);
    } else if (Array.isArray(payload.cards)) {
      state.cards = payload.cards;
      state.nextPage = payload.next_page || null;
      state.view = "board";
      if (!state.board && payload.cards.length > 0 && payload.cards[0].board) {
        const boardIds = new Set(payload.cards.map((card) => card.board && card.board.id).filter(Boolean));
        if (boardIds.size === 1) {
          state.board = payload.cards[0].board;
        }
      }
      render();
      if (state.board && state.board.id) {
        await ensureColumnsForBoard(state.board.id);
        render();
      }
    }
  }

  function filteredCards() {
    const query = state.filterQuery.trim().toLowerCase();
    return state.cards.filter((card) => {
      if (state.filterStatus !== "all" && card.status !== state.filterStatus) {
        return false;
      }
      if (!query) return true;
      const haystack = [
        `#${card.number}`,
        card.title,
        card.status,
        (card.tags || []).join(" "),
        (card.assignees || []).map((a) => a.name).join(" ")
      ].join(" ").toLowerCase();
      return haystack.includes(query);
    });
  }

  function availableStatuses() {
    const statuses = [];
    const seen = new Set();
    state.columns.forEach((column) => {
      if (column.name && !seen.has(column.name)) {
        seen.add(column.name);
        statuses.push(column.name);
      }
    });
    state.cards.forEach((card) => {
      if (card.status && !seen.has(card.status)) {
        seen.add(card.status);
        statuses.push(card.status);
      }
    });
    return statuses;
  }

  function renderHeader() {
    const header = el("header", "fizzy-header");
    const brand = el("div", "fizzy-brand");
    brand.appendChild(el("span", "fizzy-dot"));

    let heading = "Fizzy";
    if (state.view === "card" && state.selectedCard) {
      heading = state.selectedCard.board ? `${state.selectedCard.board.name} · #${state.selectedCard.number}` : `Card #${state.selectedCard.number}`;
    } else if (state.board) {
      heading = state.board.name;
    } else if (state.cards.length > 0) {
      heading = `Fizzy Cards (${state.cards.length})`;
    }
    brand.appendChild(el("h1", "fizzy-title", heading));
    header.appendChild(brand);

    const actions = el("div", "fizzy-actions");

    if (!state.canWrite) {
      actions.appendChild(el("span", "fizzy-badge fizzy-badge--readonly", "Read-only"));
    }

    if (state.view === "card" && state.cards.length > 0) {
      const backBtn = el("button", "fizzy-btn", "Back to cards");
      backBtn.type = "button";
      backBtn.addEventListener("click", () => {
        state.view = "board";
        state.selectedCard = null;
        render();
      });
      actions.appendChild(backBtn);
    }

    const refreshBtn = el("button", "fizzy-btn", state.busy ? "Updating…" : "Refresh");
    refreshBtn.type = "button";
    refreshBtn.disabled = state.busy;
    refreshBtn.addEventListener("click", handleRefresh);
    actions.appendChild(refreshBtn);

    if (state.availableDisplayModes.includes("fullscreen")) {
      const label = state.displayMode === "fullscreen" ? "Exit fullscreen" : "Fullscreen";
      const fsBtn = el("button", "fizzy-btn", label);
      fsBtn.type = "button";
      fsBtn.addEventListener("click", handleToggleDisplayMode);
      actions.appendChild(fsBtn);
    }

    integration.header(actions);
    header.appendChild(actions);
    return header;
  }

  function renderCardListItems(list) {
    list.textContent = "";
    const visible = filteredCards();

    if (visible.length === 0) {
      list.appendChild(el("div", "fizzy-empty", state.busy ? "Loading cards…" : "No matching cards."));
      return;
    }

    visible.forEach((card) => {
      const selected = state.selectedCard && state.selectedCard.id === card.id;
      const item = el("button", `fizzy-card-item${selected ? " fizzy-card-item--selected" : ""}`);
      item.type = "button";
      item.dataset.cardId = card.id;
      item.style.setProperty("--card-accent", cardAccentColor(card));

      const top = el("div", "fizzy-card-item__top");
      top.appendChild(el("span", "fizzy-card-title", card.title));
      top.appendChild(el("span", "fizzy-card-number", `#${card.number}`));
      item.appendChild(top);

      const meta = el("div", "fizzy-meta-row");
      const statusPill = el("span", "fizzy-status-pill");
      statusPill.appendChild(el("span", "fizzy-status-dot"));
      statusPill.appendChild(document.createTextNode(card.status || "Maybe?"));
      meta.appendChild(statusPill);

      if (card.golden) {
        meta.appendChild(el("span", "fizzy-badge fizzy-badge--gold", "★ Golden"));
      }

      if (Array.isArray(card.steps) && card.steps.length > 0) {
        const doneCount = card.steps.filter((step) => step.completed).length;
        meta.appendChild(el("span", "fizzy-tag", `Steps ${doneCount}/${card.steps.length}`));
      }

      if (Array.isArray(card.assignees) && card.assignees.length > 0) {
        meta.appendChild(el("span", "fizzy-tag", card.assignees.map((a) => a.name).join(", ")));
      }

      (card.tags || []).slice(0, 3).forEach((tag) => {
        meta.appendChild(el("span", "fizzy-tag", tag));
      });

      item.appendChild(meta);
      item.addEventListener("click", () => openCard(card));
      list.appendChild(item);
      integration.select(list, card);
    });
  }

  function renderCardListPanel() {
    const panel = el("section", "fizzy-list-panel");
    const toolbar = el("div", "fizzy-toolbar");
    if (state.canWrite && state.board) toolbar.appendChild(renderCreateForm(null));
    const list = el("div", "fizzy-card-list");
    list.style.marginTop = "10px";

    const searchInput = el("input", "fizzy-search");
    searchInput.type = "search";
    searchInput.name = "filter";
    searchInput.placeholder = "Filter cards by title, #number, tag, or assignee…";
    searchInput.value = state.filterQuery;
    searchInput.setAttribute("aria-label", "Filter cards");
    searchInput.addEventListener("input", (event) => {
      state.filterQuery = event.target.value;
      renderCardListItems(list);
      scheduleResizeNotification();
    });
    toolbar.appendChild(searchInput);

    const statuses = availableStatuses();
    if (statuses.length > 0) {
      const pills = el("div", "fizzy-pills");
      const allBtn = el("button", "fizzy-pill", `All (${state.cards.length})`);
      allBtn.type = "button";
      allBtn.setAttribute("aria-pressed", String(state.filterStatus === "all"));
      allBtn.addEventListener("click", () => {
        state.filterStatus = "all";
        render();
      });
      pills.appendChild(allBtn);

      statuses.forEach((status) => {
        const count = state.cards.filter((card) => card.status === status).length;
        const btn = el("button", "fizzy-pill", `${status} (${count})`);
        btn.type = "button";
        btn.setAttribute("aria-pressed", String(state.filterStatus === status));
        btn.addEventListener("click", () => {
          state.filterStatus = status;
          render();
        });
        pills.appendChild(btn);
      });
      toolbar.appendChild(pills);
    }

    panel.appendChild(toolbar);
    renderCardListItems(list);
    panel.appendChild(list);

    if (state.nextPage) {
      const moreBtn = el("button", "fizzy-btn", "Load more cards");
      moreBtn.type = "button";
      moreBtn.style.marginTop = "10px";
      moreBtn.disabled = state.busy;
      moreBtn.addEventListener("click", () => loadBoardCards(state.board && state.board.id, state.nextPage));
      panel.appendChild(moreBtn);
    }

    return panel;
  }

  function renderCardDetailPanel(card) {
    const detail = el("article", "fizzy-detail");
    detail.style.setProperty("--card-accent", cardAccentColor(card));

    const header = el("div", "fizzy-detail__header");
    const topMeta = el("div", "fizzy-meta-row");
    topMeta.appendChild(el("span", "fizzy-card-number", `#${card.number}`));
    const statusPill = el("span", "fizzy-status-pill");
    statusPill.appendChild(el("span", "fizzy-status-dot"));
    statusPill.appendChild(document.createTextNode(card.status || "Maybe?"));
    topMeta.appendChild(statusPill);
    if (card.golden) {
      topMeta.appendChild(el("span", "fizzy-badge fizzy-badge--gold", "★ Golden"));
    }
    header.appendChild(topMeta);
    header.appendChild(el("h2", "fizzy-detail__title", card.title));

    const secondaryMeta = el("div", "fizzy-meta-row");
    if (card.board && card.board.name) {
      secondaryMeta.appendChild(el("span", null, `Board: ${card.board.name}`));
    }
    if (Array.isArray(card.assignees) && card.assignees.length > 0) {
      secondaryMeta.appendChild(el("span", null, `Assignees: ${card.assignees.map((a) => a.name).join(", ")}`));
    }
    (card.tags || []).forEach((tag) => {
      secondaryMeta.appendChild(el("span", "fizzy-tag", tag));
    });
    if (secondaryMeta.childNodes.length > 0) {
      header.appendChild(secondaryMeta);
    }
    detail.appendChild(header);
    integration.actions(detail, card);

    // Description (strictly sanitized)
    if (card.description_html || card.description || state.canWrite) {
      const descSection = el("div", "fizzy-section");
      descSection.appendChild(el("div", "fizzy-section__label", "Description"));
      const rich = el("div", "fizzy-richtext");
      renderSanitizedHtml(rich, card.description_html, card.description);
      for (const preview of state.previewsByCard.get(card.id) || []) {
        if (!preview || typeof preview.src !== "string" || preview.src.length > 180000 ||
            !/^data:image\/(?:png|jpeg|webp|gif);base64,[A-Za-z0-9+/]+=*$/.test(preview.src)) continue;
        const image = el("img", "fizzy-preview");
        image.alt = preview.name || "Attached image";
        image.style.cssText = "display:block;max-width:100%;height:auto;margin:8px auto;border-radius:8px";
        image.src = preview.src;
        rich.appendChild(image);
        integration.image(rich, preview);
      }
      descSection.appendChild(rich);
      if (state.canWrite) {
        const editor = el("textarea", "fizzy-editor");
        editor.value = state.descriptionDraftByCard.has(card.id) ? state.descriptionDraftByCard.get(card.id) : (state.editHtmlByCard.get(card.id) || card.description_html || "");
        editor.setAttribute("aria-label", "Edit card description HTML");
        editor.addEventListener("input", () => state.descriptionDraftByCard.set(card.id, editor.value));
        const fileInput = el("input", "fizzy-file-input");
        fileInput.type = "file";
        fileInput.setAttribute("aria-label", "Attach a file to the description");
        const preview = el("img", "fizzy-upload-preview");
        preview.alt = "Selected attachment preview";
        fileInput.disabled = state.busy;
        preview.hidden = state.uploadPreview?.cardId !== card.id;
        if (!preview.hidden) preview.src = state.uploadPreview.src;
        fileInput.addEventListener("change", () => handleUploadAttachment(fileInput.files?.[0], editor));
        const save = el("button", "fizzy-btn fizzy-btn--primary", "Save description");
        save.type = "button";
        save.disabled = state.busy;
        save.addEventListener("click", () => handleSaveDescription(card, editor.value));
        integration.library(descSection, card, editor);
        descSection.append(editor, fileInput, preview, el("small", null, "If file selection is blocked, attach the file in chat."), save);
      }
      detail.appendChild(descSection);
    }

    // Move card controls
    const moveSection = el("div", "fizzy-section");
    moveSection.appendChild(el("div", "fizzy-section__label", "Move card"));
    const moveRow = el("div", "fizzy-move-row");

    const select = el("select", "fizzy-select");
    select.id = "fizzy-move-select";
    select.name = "destination";
    select.setAttribute("aria-label", "Move card to column");
    select.disabled = !state.canWrite || state.busy;

    const placeholder = document.createElement("option");
    placeholder.value = "";
    placeholder.textContent = "Choose destination…";
    select.appendChild(placeholder);

    state.columns.forEach((column) => {
      const option = document.createElement("option");
      option.value = `column:${column.id}`;
      option.textContent = column.name;
      if (card.column && card.column.id === column.id) {
        option.selected = true;
      }
      select.appendChild(option);
    });

    SYSTEM_COLUMNS.forEach((sys) => {
      const option = document.createElement("option");
      option.value = `system:${sys.key}`;
      option.textContent = sys.label;
      if (!card.column && card.status === sys.label) {
        option.selected = true;
      }
      select.appendChild(option);
    });

    const moveBtn = el("button", "fizzy-btn fizzy-btn--primary", "Move");
    moveBtn.type = "button";
    moveBtn.disabled = !state.canWrite || state.busy;
    moveBtn.addEventListener("click", () => handleMoveCard(card, select.value));

    moveRow.appendChild(select);
    moveRow.appendChild(moveBtn);

    if (!state.canWrite) {
      moveRow.appendChild(el("span", "fizzy-badge fizzy-badge--readonly", "Write scope required"));
    }
    moveSection.appendChild(moveRow);
    detail.appendChild(moveSection);

    // Checklist steps
    if (Array.isArray(card.steps) && card.steps.length > 0) {
      const stepsSection = el("div", "fizzy-section");
      const doneCount = card.steps.filter((step) => step.completed).length;
      stepsSection.appendChild(el("div", "fizzy-section__label", `Steps (${doneCount}/${card.steps.length})`));

      const stepsList = el("ul", "fizzy-steps");
      card.steps.forEach((step) => {
        const li = el("li", `fizzy-step${step.completed ? " fizzy-step--done" : ""}`);
        const checkbox = document.createElement("input");
        checkbox.type = "checkbox";
        checkbox.checked = Boolean(step.completed);
        checkbox.disabled = !state.canWrite || state.busy;
        checkbox.dataset.stepId = step.id;
        checkbox.setAttribute("aria-label", step.content);
        checkbox.addEventListener("change", () => handleToggleStep(card, step));
        li.appendChild(checkbox);
        li.appendChild(el("span", "fizzy-step__text", step.content));
        stepsList.appendChild(li);
      });

      stepsSection.appendChild(stepsList);
      detail.appendChild(stepsSection);
    }

    // Comments (lazy-loaded)
    const commentsSection = el("div", "fizzy-section");
    const commentsHeader = el("div", "fizzy-move-row");
    commentsHeader.appendChild(el("div", "fizzy-section__label", "Comments"));
    const comments = state.commentsByCard.get(card.id);
    if (!comments) {
      const loadBtn = el("button", "fizzy-btn", "Load comments");
      loadBtn.type = "button";
      loadBtn.disabled = state.busy;
      loadBtn.addEventListener("click", () => handleLoadComments(card));
      commentsHeader.appendChild(loadBtn);
    }
    commentsSection.appendChild(commentsHeader);

    if (comments) {
      if (comments.length === 0) {
        commentsSection.appendChild(el("div", "fizzy-empty", "No comments yet."));
      } else {
        const commentList = el("div", "fizzy-comments");
        comments.forEach((comment) => {
          const item = el("div", "fizzy-comment");
          const author = comment.creator ? comment.creator.name : "Member";
          item.appendChild(el("div", "fizzy-comment__meta", author));
          const body = el("div", "fizzy-richtext");
          renderSanitizedHtml(body, comment.body_html, comment.body);
          item.appendChild(body);
          commentList.appendChild(item);
        });
        commentsSection.appendChild(commentList);
      }
    }
    detail.appendChild(commentsSection);

    return detail;
  }

  function render() {
    root.dataset.view = state.view;
    root.textContent = "";

    root.appendChild(renderHeader());
    integration.renderWorkspace();

    if (state.banner) {
      const bannerClass = state.banner.kind === "error" ? "fizzy-banner fizzy-banner--error" : "fizzy-banner fizzy-banner--ok";
      root.appendChild(el("div", bannerClass, state.banner.text));
    }

    if (state.view === "picker") return scheduleResizeNotification();
    if (state.view === "loading") {
      root.appendChild(el("div", "fizzy-empty", "Waiting for Fizzy tool data…"));
      scheduleResizeNotification();
      return;
    }

    if (state.displayMode === "fullscreen" && state.board) {
      root.appendChild(renderKanban());
      if (state.selectedCard) root.appendChild(renderCardDetailPanel(state.selectedCard));
      scheduleResizeNotification();
      return;
    }

    const split = state.displayMode === "fullscreen" && state.cards.length > 0 && state.selectedCard;
    const workspace = el("div", `fizzy-workspace${split ? " fizzy-workspace--split" : ""}`);

    if (split) {
      workspace.appendChild(renderCardListPanel());
      workspace.appendChild(renderCardDetailPanel(state.selectedCard));
    } else if (state.view === "card" && state.selectedCard) {
      workspace.appendChild(renderCardDetailPanel(state.selectedCard));
    } else {
      workspace.appendChild(renderCardListPanel());
    }

    root.appendChild(workspace);
    scheduleResizeNotification();
  }

  let resizeQueued = false;
  function scheduleResizeNotification() {
    if (resizeQueued) return;
    resizeQueued = true;
    requestAnimationFrame(() => {
      resizeQueued = false;
      const rect = root.getBoundingClientRect();
      sendNotification("ui/notifications/size-changed", {
        width: Math.ceil(rect.width),
        height: Math.ceil(rect.height)
      });
    });
  }

  function handleHostMessage(event) {
    if (event.source !== window.parent) return;
    if (trustedOrigin !== null && event.origin !== trustedOrigin) return;

    const msg = event.data;
    if (!msg || typeof msg !== "object" || msg.jsonrpc !== "2.0") return;

    // Response to one of our outgoing JSON-RPC requests
    if (msg.id !== undefined && (msg.result !== undefined || msg.error !== undefined) && !msg.method) {
      const pending = pendingRequests.get(msg.id);
      if (!pending) return;

      if (trustedOrigin === null) {
        trustedOrigin = event.origin;
      }

      clearTimeout(pending.timer);
      pendingRequests.delete(msg.id);

      if (msg.error) {
        pending.reject(new Error(msg.error.message || "Host returned error"));
      } else {
        pending.resolve(msg.result);
      }
      return;
    }

    // Host-initiated request or notification
    if (typeof msg.method !== "string") return;
    if (!state.initialized) return;

    switch (msg.method) {
      case "openai/notifications/navigate":
      case "openai/notifications/deepLink":
        integration.navigate(msg.params?.url);
        break;
      case "ui/notifications/tool-input": {
        const args = msg.params && msg.params.arguments;
        if (args && typeof args === "object") {
          if (typeof args.account_id === "string" && args.account_id) {
            const changed = state.accountId && args.account_id !== state.accountId;
            setAccountId(args.account_id);
            if (changed) render();
          }
        }
        break;
      }
      case "ui/notifications/tool-result": {
        applyToolResult(msg.params);
        break;
      }
      case "ui/notifications/tool-cancelled": {
        const reason = msg.params && msg.params.reason;
        state.banner = { kind: "error", text: reason ? `Cancelled: ${reason}` : "Operation cancelled" };
        render();
        break;
      }
      case "ui/notifications/host-context-changed": {
        applyHostContext(msg.params);
        render();
        break;
      }
      case "ui/resource-teardown": {
        if (msg.id !== undefined) {
          postToHost({ jsonrpc: "2.0", id: msg.id, result: {} });
        }
        break;
      }
      default:
        break;
    }
  }

  window.addEventListener("message", handleHostMessage);

  if (typeof ResizeObserver === "function") {
    const observer = new ResizeObserver(scheduleResizeNotification);
    observer.observe(root);
  }

  // Some ChatGPT hosts supply initial widget data through globals only.
  // Prefer the standard result notification, and never replay stale globals.
  function loadInitialOutput() {
    const host = window.openai;
    if (state.view !== "loading" || !host || !host.toolOutput) return;
    applyToolResult({ structuredContent: host.toolOutput, _meta: host.toolResponseMetadata });
  }

  window.addEventListener("openai:set_globals", loadInitialOutput);

  async function boot() {
    try {
      const initResult = await sendRequest("ui/initialize", {
        protocolVersion: PROTOCOL_VERSION,
        appInfo: { name: "fizzy-board-app", version: "1.0.0" },
        appCapabilities: {
          availableDisplayModes: [ "inline", "fullscreen" ]
        }
      });
      state.initialized = true;
      integration.capabilities(initResult?.hostCapabilities || {});
      if (initResult && initResult.hostContext) {
        applyHostContext(initResult.hostContext);
      }
      sendNotification("ui/notifications/initialized", {});
      setTimeout(loadInitialOutput, 100);
      render();
    } catch (error) {
      if (state.view !== "loading") return;
      state.banner = { kind: "error", text: error.message || "Failed to initialize MCP App host bridge" };
      render();
    }
  }

  setTimeout(loadInitialOutput, 500);
  boot();
})();
