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
    listLimit: 5,
    editingId: null,
    composer: null,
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

  const integration = createFizzyIntegration({ state, root, el, icon, render, sendRequest, callTool, applyToolResult, clearAccountData, setAccountId, openCard });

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

  function sanitizeNode(node, doc, attachment) {
    if (node.nodeType === Node.TEXT_NODE) {
      return doc.createTextNode(node.nodeValue || "");
    }

    if (node.nodeType !== Node.ELEMENT_NODE) {
      return null;
    }

    const tag = node.tagName.toUpperCase();
    if (tag === "ACTION-TEXT-ATTACHMENT") {
      return attachment ? attachment(node) : doc.createTextNode(node.getAttribute("caption") || node.getAttribute("filename") || "");
    }
    if (DROP_SUBTREE_TAGS.has(tag)) {
      return null;
    }

    if (!ALLOWED_TAGS.has(tag)) {
      const fragment = doc.createDocumentFragment();
      Array.from(node.childNodes).forEach((child) => {
        const clean = sanitizeNode(child, doc, attachment);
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
        const clean = sanitizeNode(child, doc, attachment);
        if (clean) anchorOrSpan.appendChild(clean);
      });
      return anchorOrSpan;
    }

    const el = doc.createElement(tag.toLowerCase());
    Array.from(node.childNodes).forEach((child) => {
      const clean = sanitizeNode(child, doc, attachment);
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

  // Keep signed Action Text embeds in an inert template. Only their labels enter the editor.
  function descriptionEditor(card) {
    const original = state.descriptionDraftByCard.get(card.id) ?? state.editHtmlByCard.get(card.id) ?? card.description_html;
    const template = document.createElement("template");
    if (original != null) template.innerHTML = original;
    else template.content.textContent = card.description || "";
    const field = el("div", "fizzy-editor");
    field.contentEditable = "plaintext-only";
    field.setAttribute("role", "textbox");
    field.setAttribute("aria-multiline", "true");
    field.setAttribute("aria-label", "Edit card description");
    const attachments = [];
    function chip(node) {
      const label = el("span", "fz-file");
      label.contentEditable = "false";
      label.dataset.embed = attachments.length;
      label.append(icon("attachment"), document.createTextNode(node.getAttribute("filename") || "Attachment"));
      attachments.push(node);
      return label;
    }
    for (const child of template.content.childNodes) {
      const clean = sanitizeNode(child, document, chip);
      if (clean) field.append(clean);
    }

    let changed = false;
    function value() {
      if (!changed && original != null) return original;
      const draft = document.createElement("template");
      draft.content.append(...field.cloneNode(true).childNodes);
      const remaining = new Set(attachments);
      for (const label of draft.content.querySelectorAll("[data-embed]")) {
        const embed = attachments[Number(label.dataset.embed)];
        if (remaining.delete(embed)) label.replaceWith(embed.cloneNode(true));
        else label.remove();
      }
      // Replacing all the text must never silently detach files.
      for (const embed of remaining) draft.content.append(embed.cloneNode(true));
      return draft.innerHTML;
    }
    field.addEventListener("input", () => {
      changed = true;
      state.descriptionDraftByCard.set(card.id, value());
    });
    return { field, value };
  }

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined && text !== null) node.textContent = String(text);
    return node;
  }

  function icon(name) {
    const mark = el("span", "fz-icon fz-icon--" + name);
    mark.setAttribute("aria-hidden", "true");
    return mark;
  }

  function action(label, name, handler, compact = false) {
    const button = el("button", compact ? "fizzy-btn fz-icon-btn" : "fizzy-btn");
    button.type = "button";
    button.title = label;
    button.setAttribute("aria-label", label);
    button.append(icon(name));
    if (!compact) button.append(document.createTextNode(label));
    button.addEventListener("click", handler);
    return button;
  }

  function cardAccentColor(card) {
    if (!card.column && card.status === "Done") return "var(--fz-done)";
    if (!card.column && card.status === "Not Now") return "var(--color-card-1)";
    if (!card.column && card.status === "Maybe?") return "var(--color-card-6)";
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
    state.composer = state.editingId = null;
    state.listLimit = 5;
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
    if (state.selectedCard?.id !== card.id) state.editingId = null;
    state.selectedCard = card;
    state.view = "card";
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
      state.filterQuery = "";
      state.filterStatus = "all";
      state.composer = null;
      state.editingId = null;
      state.view = "card";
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
      state.editingId = null;
      state.editHtmlByCard.set(card.id, html);
      state.uploadPreview = null;
      state.selectedCard = payload.card;
      upsertCardInList(payload.card);
      state.banner = { kind: "ok", text: "Description saved" };
      render();
    }
  }

  async function handleUploadAttachment(file, editor) {
    if (!state.canWrite || !state.board || !file) return;
    const accountId = state.accountId;
    const boardId = state.board.id;
    const cardId = state.selectedCard && state.selectedCard.id;
    if (cardId) state.descriptionDraftByCard.set(cardId, editor.value());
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

  function startCard(columnId) {
    state.composer = columnId || "board";
    render();
    root.querySelector(".fizzy-create-form input")?.focus();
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
    description.placeholder = "Description (optional)";
    description.setAttribute("aria-label", "New card description");
    description.value = draft.description;
    description.disabled = !state.canWrite || state.busy;
    const create = el("button", "fizzy-btn fizzy-btn--primary", "Add card");
    create.type = "button";
    create.disabled = !state.canWrite || state.busy;
    const cancel = action("Cancel", "close", () => {
      state.composer = null;
      state.createDraftsByColumn.delete(draftKey);
      render();
    });
    const controls = el("div", "fizzy-actions");
    controls.append(create, cancel);
    form.append(title, description, controls);
    form.addEventListener("keydown", event => {
      if (event.key === "Escape") cancel.click();
    });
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

  function boardToolbar() {
    const toolbar = el("div", "fizzy-board-toolbar");
    const field = el("label", "fz-search-field");
    const search = el("input", "fizzy-search");
    search.type = "search";
    search.name = "filter";
    search.placeholder = "Search cards";
    search.setAttribute("aria-label", "Filter cards");
    search.value = state.filterQuery;
    search.addEventListener("input", () => {
      const cursor = search.selectionStart;
      state.filterQuery = search.value;
      state.listLimit = 5;
      render();
      const next = root.querySelector(".fizzy-board-toolbar input");
      next?.focus({ preventScroll: true });
      if (cursor !== null) next?.setSelectionRange(cursor, cursor);
    });
    field.append(icon("search"), search);
    const filter = el("select", "fizzy-select fz-status-filter");
    filter.setAttribute("aria-label", "Filter by status");
    filter.add(new Option("All statuses", "all"));
    for (const status of availableStatuses()) filter.add(new Option(status, status));
    filter.value = state.filterStatus;
    filter.addEventListener("change", () => {
      state.filterStatus = filter.value;
      state.listLimit = 5;
      render();
    });
    toolbar.append(field, filter);
    if (state.canWrite && state.board) {
      const add = action("New card", "add", () => startCard(null));
      add.disabled = state.busy;
      add.classList.add("fizzy-btn--primary");
      toolbar.append(add);
    }
    return toolbar;
  }

  function cardRow(card, kanban) {
    const row = el("div", kanban ? "fz-tile" : "fz-row");
    const item = el("button", kanban ? "fizzy-card-item card" : "fizzy-card-item");
    item.type = "button";
    item.dataset.cardId = card.id;
    item.addEventListener("click", async () => {
      await openCard(card);
      if (state.selectedCard?.id === card.id) root.querySelector(".fizzy-detail")?.scrollIntoView({ block: "nearest" });
    });
    item.style.setProperty("--card-color", cardAccentColor(card));
    if (state.selectedCard?.id === card.id) item.setAttribute("aria-current", "true");

    const title = el("span", "fizzy-card-title", card.title);
    const number = el("span", "card__id", "#" + card.number);
    const meta = el("span", "fz-card-meta");
    if (card.golden) meta.append(el("span", "fz-star", "★"));
    if (!kanban) {
      const status = el("span", "fz-state", card.status);
      meta.append(status);
    }
    if (card.steps?.length) {
      const done = card.steps.filter(step => step.completed).length;
      const steps = el("span", "fz-steps");
      steps.append(icon("check-circle"), document.createTextNode(done + "/" + card.steps.length));
      if (done === card.steps.length) steps.classList.add("is-complete");
      meta.append(steps);
    }
    if (kanban) {
      const top = el("span", "card__header");
      const tab = el("span", "card__board");
      tab.append(number);
      top.append(tab, meta);
      title.classList.add("card__title");
      item.append(top, title);
      const foot = el("span", "fz-card-foot");
      for (const tag of (card.tags || []).slice(0, 2)) foot.append(el("span", "fizzy-tag", tag));
      if (card.assignees?.length) foot.append(el("span", "fz-assignees", card.assignees.map(a => a.name).join(", ")));
      if (foot.childElementCount) item.append(foot);
    } else {
      item.append(number, title, meta);
    }
    row.append(item);
    integration.select(row, card);
    return row;
  }

  function loadMore() {
    const more = el("button", "fizzy-btn fz-more", "Load more cards");
    more.type = "button";
    more.disabled = state.busy;
    more.addEventListener("click", () => {
      state.listLimit += 5;
      loadBoardCards(state.board?.id, state.nextPage);
    });
    return more;
  }

  function renderKanban() {
    const board = el("section", "fizzy-kanban");
    const visible = filteredCards();
    const columns = state.columns;
    const lanes = [
      ...columns.map((column) => ({ key: `column:${column.id}`, label: column.name, column })),
      ...SYSTEM_COLUMNS.map((system) => ({ key: `system:${system.key}`, label: system.label, system }))
    ];
    const cardsInLane = (card, lane) => lane.column ? card.column?.id === lane.column.id : !card.column && card.status === lane.system.label;
    lanes.forEach((laneData) => {
      const { column, label, key } = laneData;
      const cards = visible.filter(card => cardsInLane(card, laneData));
      const composing = state.composer === (column?.id || "board") && (column || key === "system:maybe");
      const lane = el("section", "fizzy-lane");
      lane.style.setProperty("--lane", cardAccentColor({ column, status: label }));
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
      const heading = el("header", "fizzy-lane__title");
      heading.append(el("h2", null, label), el("span", "fz-count", cards.length));
      lane.append(heading);
      if (composing && state.canWrite) lane.append(renderCreateForm(column?.id));
      cards.forEach(card => {
        const row = cardRow(card, true);
        const item = row.querySelector(".fizzy-card-item");
        item.draggable = state.canWrite;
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
        lane.append(row);
      });
      if (!composing && state.canWrite && (column || key === "system:maybe")) {
        const add = action("Add card", "add", () => startCard(column?.id));
        add.classList.add("fz-add");
        add.disabled = state.busy;
        lane.append(add);
      } else if (!cards.length && !composing) {
        lane.append(el("span", "fz-no-cards", "No cards"));
      }
      board.append(lane);
      if (!state.canWrite || visible.length === cards.length) return;
      const fallback = el("select", "fizzy-select");
      fallback.setAttribute("aria-label", `Move a card into ${label}`);
      fallback.disabled = !state.canWrite || state.busy;
      const prompt = document.createElement("option");
      prompt.value = "";
      prompt.textContent = "Move card here…";
      fallback.appendChild(prompt);
      visible.filter(card => !cardsInLane(card, laneData)).forEach((card) => {
        const option = document.createElement("option");
        option.value = card.id;
        option.textContent = `#${card.number} ${card.title}`;
        fallback.appendChild(option);
      });
      fallback.addEventListener("change", () => {
        const card = state.cards.find((item) => item.id === fallback.value);
        if (card) handleMoveCard(card, key);
      });
      const move = el("label", "fz-move-here");
      move.title = "Move a card into " + label;
      move.append(icon("menu-dots-horizontal"), fallback);
      heading.append(move);
    });
    if (!visible.length && (state.filterQuery.trim() || state.filterStatus !== "all")) board.prepend(el("div", "fizzy-empty", "No matching cards"));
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
    brand.append(icon("board"));

    let heading = "Fizzy";
    if (state.view === "card" && state.selectedCard && state.displayMode !== "fullscreen") {
      heading = state.selectedCard.board ? `${state.selectedCard.board.name} · #${state.selectedCard.number}` : `Card #${state.selectedCard.number}`;
    } else if (state.board && state.view !== "picker") {
      heading = state.board.name;
    } else if (state.cards.length > 0 && state.view !== "picker") {
      heading = `Fizzy Cards (${state.cards.length})`;
    }
    brand.appendChild(el("h1", "fizzy-title", heading));
    if (state.view === "board" && state.board) brand.append(el("span", "fz-count", state.cards.length + (state.nextPage ? "+" : "")));
    header.appendChild(brand);

    const actions = el("div", "fizzy-actions");

    if (!state.canWrite && !["loading", "picker"].includes(state.view)) {
      actions.appendChild(el("span", "fizzy-badge fizzy-badge--readonly", "Read-only"));
    }

    if (state.view === "card" && state.cards.length > 0 && state.displayMode !== "fullscreen") {
      const backBtn = el("button", "fizzy-btn", "Back to cards");
      backBtn.type = "button";
      backBtn.addEventListener("click", () => {
        state.selectionVersion++;
        state.view = "board";
        state.selectedCard = null;
        render();
      });
      actions.appendChild(backBtn);
    }

    if (!["picker", "loading"].includes(state.view)) {
      const refresh = action(state.busy ? "Updating…" : "Refresh", "refresh", handleRefresh, true);
      refresh.disabled = state.busy;
      actions.append(refresh);
    }
    const full = state.displayMode === "fullscreen";
    if (state.availableDisplayModes.includes(full ? "inline" : "fullscreen")) {
      actions.append(action(full ? "Exit fullscreen" : "Fullscreen", full ? "collapse" : "expand", handleToggleDisplayMode, true));
    }

    integration.header(actions);
    header.appendChild(actions);
    return header;
  }

  function renderCardListPanel() {
    const panel = el("section", "fizzy-list-panel");
    const list = el("div", "fizzy-card-list");
    panel.append(boardToolbar());
    if (state.composer && state.canWrite && state.board) panel.append(renderCreateForm(state.composer === "board" ? null : state.composer));
    const visible = filteredCards();
    if (!visible.length) list.append(el("div", "fizzy-empty", state.busy ? "Loading cards…" : "No matching cards"));
    visible.slice(0, state.listLimit).forEach(card => list.append(cardRow(card, false)));
    panel.append(list);
    if (visible.length > state.listLimit) {
      const more = el("button", "fizzy-btn fz-more", "Show more (" + (visible.length - state.listLimit) + ")");
      more.type = "button";
      more.addEventListener("click", () => { state.listLimit += 5; render(); });
      panel.append(more);
    } else if (state.nextPage) panel.append(loadMore());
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
    if (state.displayMode === "fullscreen" && state.board) {
      const close = action("Close card", "close", () => {
        state.selectionVersion++;
        state.selectedCard = null;
        state.view = "board";
        render();
        [...root.querySelectorAll(".fizzy-card-item")].find(item => item.dataset.cardId === card.id)?.focus();
      }, true);
      close.classList.add("fz-close");
      topMeta.append(close);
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
        image.addEventListener("error", () => image.remove());
        image.src = preview.src;
        rich.appendChild(image);
        integration.image(rich, preview);
      }
      if (!state.canWrite || state.editingId !== card.id) descSection.appendChild(rich);
      if (state.canWrite && state.editingId !== card.id) {
        const edit = el("button", "fizzy-btn fz-edit", "Edit description");
        edit.type = "button";
        edit.disabled = state.busy;
        edit.addEventListener("click", () => {
          state.editingId = card.id;
          render();
          root.querySelector(".fizzy-detail .fizzy-editor")?.focus();
        });
        descSection.append(edit);
      } else if (state.canWrite) {
        const editor = descriptionEditor(card);
        descSection.append(editor.field);
        const uploads = el("div", "fizzy-actions");
        const fileInput = el("input", "fizzy-file-input");
        fileInput.type = "file";
        fileInput.setAttribute("aria-label", "Attach a file to the description");
        fileInput.disabled = state.busy;
        fileInput.addEventListener("change", () => handleUploadAttachment(fileInput.files?.[0], editor));
        const attach = action("Add file", "attachment", () => fileInput.click());
        attach.disabled = state.busy;
        uploads.append(attach, fileInput);
        integration.library(uploads, card, editor);
        descSection.append(uploads);
        if (state.uploadPreview?.cardId === card.id && state.uploadPreview.src) {
          const preview = el("img", "fizzy-upload-preview");
          preview.alt = "Selected attachment preview";
          preview.src = state.uploadPreview.src;
          preview.addEventListener("error", () => preview.remove());
          descSection.append(preview);
        }
        const save = el("button", "fizzy-btn fizzy-btn--primary", "Save description");
        save.type = "button";
        save.disabled = state.busy;
        save.addEventListener("click", () => handleSaveDescription(card, editor.value()));
        const cancel = action("Cancel", "close", () => {
          state.editingId = null;
          state.descriptionDraftByCard.delete(card.id);
          state.uploadPreview = null;
          render();
        });
        const controls = el("div", "fizzy-actions");
        controls.append(save, cancel);
        descSection.append(controls);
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
      const layout = el("div", "fz-layout");
      const board = el("div", "fz-board");
      board.append(boardToolbar(), renderKanban());
      if (state.nextPage) board.append(loadMore());
      layout.append(board);
      if (state.selectedCard) {
        layout.classList.add("fz-layout--open");
        layout.append(renderCardDetailPanel(state.selectedCard));
      }
      root.append(layout);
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
