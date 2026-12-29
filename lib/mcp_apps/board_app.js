(() => {
  "use strict";

  const PROTOCOL_VERSION = "2026-01-26";
  const SYSTEM_COLUMNS = [
    { key: "maybe", label: "Maybe?" },
    { key: "not_now", label: "Not Now" },
    { key: "done", label: "Done" }
  ];

  const PREVIEW = /^data:image\/(?:png|jpeg|webp|gif);base64,[A-Za-z0-9+/]+=*$/;

  const root = document.getElementById("app");
  let nextRpcId = 1;
  let trustedOrigin = null;
  const pendingRequests = new Map();

  const state = {
    initialized: false,
    canWrite: false,
    actor: null,
    canReview: false,
    platform: null,
    highlights: new Set(),
    occlusions: [],
    displayMode: "inline",
    availableDisplayModes: [ "inline" ],
    accountId: null,
    board: null,
    crossBoard: false,
    columns: [],
    cards: [],
    pages: [],
    nextPage: null,
    searchNextPage: null,
    listArguments: {},
    hasList: false,
    selectedCard: null,
    commentsByCard: new Map(),
    editHtmlByCard: new Map(),
    previewsByCard: new Map(),
    coversByCard: new Map(),
    detailsByCard: new Map(),
    showsHistory: false,
    editors: new Map(),
    cardDrafts: new Map(),
    foldedLanes: new Map(),
    composer: null,
    laneFilter: null,
    activeLane: null,
    listLimit: 5,
    view: "loading",
    filterQuery: "",
    found: null,
    busy: false,
    pendingCalls: 0,
    contextVersion: 0,
    selectionVersion: 0,
    listRequestVersion: 0,
    searchRequestVersion: 0,
    commentRequestVersion: 0,
    columnsRequestVersion: 0,
    syncedAt: 0,
    banner: null
  };

  const richText = createFizzyRichText({ el, icon });
  const cardPages = createFizzyCardPages({ state, callTool });
  const integration = createFizzyIntegration({ state, root, render: () => render(), sendRequest, callTool, applyToolResult, clearAccountData, resetBoard, editCard });
  const controls = createFizzyCardControls({ state, render, integration, richText, withAccount, callTool, writeCard, createOnce, replaceCard, handleUpload, handleLoadComments, notify });
  const review = createFizzyReview({ state, render, callTool, withAccount, applyToolResult, controls, notify, refresh });
  const views = createFizzyViews({
    state, root, integration, richText, controls, review,
    actions: {
      open: openCard, closeCard, refresh: handleRefresh, resized: scheduleResizeNotification, toggleDisplayMode: handleToggleDisplayMode,
      move: handleMoveCard, toggleStep: handleToggleStep, loadMore, searchBoard, loadComments: handleLoadComments,
      edit: editCard, saveCard, cancelEdit, upload: handleUpload, compose, cancelCompose, draftCard, create: handleCreateCard
    }
  });
  const webMcp = createFizzyWebMcp({ state, visibleCards: views.filteredCards, openCard, filter: views.filterBy, reveal: views.reveal });
  const notices = el("div", "fz-notices");
  document.body.append(notices);
  let noticeTimer;

  function render() {
    views.render();
    webMcp.sync();
    renderNotice();
  }

  // Lives outside the redrawn tree so screen readers hear each message once.
  function renderNotice() {
    if (notices.banner === state.banner) return;
    notices.banner = state.banner;
    clearTimeout(noticeTimer);
    if (!state.banner) return notices.replaceChildren();

    const { kind, text, undo } = state.banner;
    const dismiss = () => {
      state.banner = null;
      renderNotice();
    };
    const notice = el("div", "fizzy-banner fizzy-banner--" + kind, el("span", null, text),
      undo && button("Undo", { className: "fz-btn--quiet", onClick: undo }),
      kind === "error" && button("Dismiss", { icon: "close", compact: true, onClick: dismiss }));
    notice.setAttribute("role", kind === "error" ? "alert" : "status");
    notices.replaceChildren(notice);
    if (kind !== "error") noticeTimer = setTimeout(dismiss, 6000);
  }

  function notify(kind, text, undo) {
    state.banner = { kind, text, undo };
    render();
  }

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
    if ("platform" in context) state.platform = context.platform;
    if (Array.isArray(context["openai/occludingRects"])) state.occlusions = context["openai/occludingRects"];

    if (context.theme === "dark" || context.theme === "light") {
      document.documentElement.dataset.theme = context.theme;
    }

    if (context.displayMode) {
      state.displayMode = context.displayMode;
      if (state.displayMode === "inline" && state.selectedCard) state.view = "card";
      document.documentElement.dataset.displayMode = context.displayMode;
    }
    layoutComposer();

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

  function layoutComposer() {
    let bottom = 0;
    if (state.displayMode === "fullscreen") {
      for (const rect of state.occlusions) {
        if (!rect || ![rect.x, rect.y, rect.width, rect.height].every(Number.isFinite)) continue;
        if (rect.width > 0 && rect.height > 0 && rect.x < window.innerWidth && rect.x + rect.width > 0 && rect.y > 0 && rect.y < window.innerHeight) {
          bottom = Math.max(bottom, window.innerHeight - rect.y);
        }
      }
    }
    document.documentElement.style.setProperty("--composer-inset", bottom + "px");
  }

  function parseToolPayload(toolResult) {
    if (!toolResult || typeof toolResult !== "object") return null;

    const responseAccountId = toolResult._meta && toolResult._meta["fizzy/context"] && toolResult._meta["fizzy/context"].account_id;
    if (responseAccountId) setAccountId(responseAccountId);
    const actor = toolResult._meta?.["fizzy/context"]?.user;
    if (actor && state.actor && actor.id !== state.actor.id) clearAccountData();
    if (actor) state.actor = actor;

    if (toolResult._meta && toolResult._meta["fizzy/capabilities"]) {
      state.canWrite = Boolean(toolResult._meta["fizzy/capabilities"].write);
      state.canReview = toolResult._meta["fizzy/capabilities"].review === true;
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
      Object.entries(toolResult._meta?.["fizzy/cards"] || {}).forEach(entry => state.detailsByCard.set(...entry));
      if (payload.card && typeof editHtml === "string") state.editHtmlByCard.set(payload.card.id, editHtml);
      if (payload.card && typeof payload.text === "string") {
        review.remember(payload.card, toolResult._meta?.["fizzy/pendingReview"]);
        rememberPreviews(payload.card.id, toolResult._meta && toolResult._meta["fizzy/previews"]);
        const [ cover ] = [ toolResult._meta?.["fizzy/cover"] ].filter(isSafePreview);
        if (cover) state.coversByCard.set(payload.card.id, cover);
        else state.coversByCard.delete(payload.card.id);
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

  function isSafePreview(preview) {
    return typeof preview?.src === "string" && preview.src.length <= 180000 && PREVIEW.test(preview.src);
  }

  // A file uploaded here keeps its local preview until Fizzy has one of its own.
  function rememberPreviews(cardId, previews) {
    const safe = (Array.isArray(previews) ? previews.slice(0, 3) : []).filter(isSafePreview);
    const local = (state.previewsByCard.get(cardId) || []).filter(preview => preview.local && !safe.some(({ name }) => name === preview.name));
    state.previewsByCard.set(cardId, [ ...safe, ...local ]);
  }

  function clearAccountData(options) {
    integration.reset(options);
    resetBoard();
    state.banner = null;
    state.canWrite = false;
    state.canReview = false;
    state.actor = null;
    controls.reset();
    state.commentsByCard.clear();
    state.editHtmlByCard.clear();
    state.previewsByCard.clear();
    state.coversByCard.clear();
    state.detailsByCard.clear();
    state.editors.clear();
    state.cardDrafts.clear();
    state.view = "loading";
  }

  function resetBoard() {
    review.reset();
    state.contextVersion += 1;
    state.listRequestVersion++;
    state.searchRequestVersion++;
    state.commentRequestVersion++;
    state.syncedAt = 0;
    state.draggedCardId = null;
    state.board = null;
    state.crossBoard = false;
    state.columns = [];
    state.cards = [];
    state.highlights.clear();
    state.pages = [];
    state.nextPage = null;
    state.searchNextPage = null;
    state.listArguments = {};
    state.hasList = false;
    state.selectedCard = null;
    state.composer = null;
    state.laneFilter = null;
    state.activeLane = null;
    state.foldedLanes.clear();
    state.listLimit = 5;
    state.filterQuery = "";
    state.found = null;
  }

  function setAccountId(accountId) {
    const nextAccountId = String(accountId);
    if (state.accountId && nextAccountId !== state.accountId) clearAccountData();
    state.accountId = nextAccountId;
  }

  function upsertCardInList(card) {
    for (const list of [ state.cards, state.found?.cards ]) {
      const index = list?.findIndex(item => item.id === card.id);
      if (index >= 0) list[index] = card;
    }
  }

  function forgetCard(id) {
    controls.forget(id);
    state.cards = state.cards.filter(card => card.id !== id);
    if (state.found) state.found.cards = state.found.cards.filter(card => card.id !== id);
    for (const cache of [ state.editors, state.editHtmlByCard, state.detailsByCard, state.previewsByCard, state.coversByCard, state.commentsByCard ]) cache.delete(id);
    if (state.selectedCard?.id === id) {
      state.selectedCard = null;
      state.view = "board";
      state.selectionVersion++;
    }
    integration.forget(id);
  }

  // A quiet call leaves the controls and any message alone, for reads the person didn't ask for.
  async function callTool(name, args, { quiet = false, current = () => true, onError } = {}) {
    const contextVersion = state.contextVersion;
    const active = () => contextVersion === state.contextVersion && current();
    if (!quiet) {
      state.pendingCalls += 1;
      state.busy = true;
      state.banner = null;
      render();
    }
    try {
      const result = await sendRequest("tools/call", { name, arguments: args || {} });
      if (!active()) return null;
      if (result?.isError) {
        const error = new Error(result.content?.[0]?.text || "Tool request failed");
        if (result._meta?.["mcp/www_authenticate"]) error.code = -32003;
        throw error;
      }
      return parseToolPayload(result);
    } catch (error) {
      if (!active()) return null;
      if (error.code === -32004 && args.card_id && [ "card_show", "comment_list" ].includes(name)) {
        forgetCard(args.card_id);
      } else if (error.code === -32004 && (name === "card_list" || name.startsWith("review_"))) {
        clearAccountData({ revoke: true });
        state.view = "picker";
        state.banner = { kind: "error", text: "This list is no longer available." };
        render();
      }
      if (!quiet) state.banner = { kind: "error", text: error.message || "Request failed" };
      onError?.(error);
      return null;
    } finally {
      if (!quiet) {
        state.pendingCalls = Math.max(0, state.pendingCalls - 1);
        state.busy = state.pendingCalls > 0;
        render();
      }
    }
  }

  function withAccount(args) {
    return state.accountId ? { ...args, account_id: state.accountId } : args;
  }

  async function ensureColumnsForBoard(boardId) {
    if (!boardId || (state.board?.id === boardId && state.columns.length > 0)) return;

    const requestVersion = ++state.columnsRequestVersion;
    const contextVersion = state.contextVersion;
    const payload = await callTool("column_list", withAccount({ board_id: boardId }));
    if (contextVersion === state.contextVersion && requestVersion === state.columnsRequestVersion && state.board?.id === boardId && Array.isArray(payload?.columns)) {
      state.columns = payload.columns;
    }
  }

  async function loadCards({ append = false, quiet = false } = {}) {
    const version = ++state.listRequestVersion;
    const current = () => version === state.listRequestVersion && (!quiet || (!state.busy && !state.draggedCardId));
    const result = await cardPages.load(state.listArguments, state.pages, { append, quiet, current });
    if (!current() || !result) return;
    Object.assign(state, result);
    if (append) state.listLimit += 10;
    state.syncedAt = Date.now();
    integration.reconcile(state.cards, { verify: !append });
    render();
  }

  async function loadBoard() {
    state.hasList = true;
    state.listArguments = { board_id: state.board.id };
    if (root.dataset.compact === "true") state.listArguments.projection = "compact";
    state.pages = [];
    return loadCards();
  }

  function loadMore() {
    return loadCards({ append: true });
  }

  async function searchBoard({ refresh = false, quiet = false } = {}) {
    const query = state.filterQuery.trim();
    if (!query) return;
    const previous = state.found?.query === query ? state.found.pages : [];
    const version = ++state.searchRequestVersion;
    const current = () => version === state.searchRequestVersion && (!quiet || (!state.busy && !state.draggedCardId));
    const filters = { ...state.listArguments, query, limit: 50 };
    const result = await cardPages.load(filters, previous, { append: !refresh && previous.length > 0, quiet, current });
    if (!result || !current()) return;
    state.found = { query, ...result };
    state.searchNextPage = result.nextPage;
    integration.reconcile(result.cards, { verify: refresh });
    state.syncedAt = Date.now();
    render();
  }

  async function openCard(card) {
    const contextVersion = state.contextVersion;
    const selectionVersion = ++state.selectionVersion;
    const isCurrent = () => contextVersion === state.contextVersion && selectionVersion === state.selectionVersion;
    if (!state.selectedCard && state.displayMode !== "fullscreen") state.listScroll = window.scrollY;
    state.selectedCard = card;
    state.view = state.displayMode === "fullscreen" && state.cards.length > 0 ? "board" : "card";
    expectComments(card);
    render();
    root.querySelector(".btn--back")?.focus({ preventScroll: true });

    const payload = await callTool("card_show", withAccount({ card_id: card.id }), { current: isCurrent });
    if (!isCurrent() || !payload?.card) return;
    await showCard(payload);
    if (isCurrent()) await loadExpectedComments(card);
  }

  // A card has room for its comments in fullscreen. In chat they wait to be asked for.
  function expectComments(card) {
    if (state.displayMode === "fullscreen" && !state.commentsByCard.has(card.id)) state.loadingComments = card.id;
  }

  async function loadExpectedComments(card) {
    if (state.loadingComments === card.id) await handleLoadComments(card, null, { quiet: true });
  }

  async function showCard({ card, metadata }) {
    if (metadata?.account_id) setAccountId(metadata.account_id);
    state.selectedCard = card;
    upsertCardInList(card);
    integration.reconcile([ card ]);
    state.syncedAt = Date.now();
    if (card.board) {
      if (state.board && state.board.id !== card.board.id) state.columns = [];
      state.board = card.board;
    }
    render();
    await ensureColumnsForBoard(card.board?.id);
    render();
  }

  // An unfinished edit stays in `state.editors`, so opening the card again picks it up.
  function closeCard() {
    const id = state.selectedCard?.id;
    state.selectionVersion++;
    state.selectedCard = null;
    state.loadingComments = null;
    state.view = state.returnReview && state.canReview ? "review" : "board";
    state.returnReview = false;
    if (state.view === "review") return review.resume();
    render();
    views.find("key", "card:" + id)?.focus({ preventScroll: true });
    if (state.displayMode !== "fullscreen") window.scrollTo(0, state.listScroll || 0);
    if (state.board && !state.hasList) loadBoard();
  }

  async function handleMoveCard(card, destination) {
    if (state.busy || !state.canWrite || !card) return;
    const origin = placeOf(card);
    const column = state.columns.find(item => "column:" + item.id === destination);
    const system = SYSTEM_COLUMNS.find(item => "system:" + item.key === destination);
    if (destination === origin || (!column && !system)) return;

    replaceCard({ ...card, column: column || null, status: column ? column.name : system.label });
    if (state.displayMode === "fullscreen") state.activeLane = state.selectedCard ? state.activeLane : destination;
    render();
    const contextVersion = state.contextVersion;
    const payload = await writeCard("move_card", card, column ? { column_id: column.id } : { target: system.key });
    if (contextVersion !== state.contextVersion) return;
    replaceCard(payload?.card || payload?.current || card);
    if (payload?.card) {
      const { column_id, column_ids } = state.listArguments;
      const destination = payload.card.column?.id;
      if (column_id && column_id !== destination || column_ids && !column_ids.includes(destination)) {
        state.cards = state.cards.filter(item => item.id !== card.id);
        if (state.found) state.found.cards = state.found.cards.filter(item => item.id !== card.id);
      }
      integration.reconcile([ payload.card ]);
      notify("ok", `Moved #${payload.card.number} to ${payload.card.status}`, () => handleMoveCard(payload.card, origin));
    }
    else render();
  }

  function placeOf(card) {
    return card.column ? "column:" + card.column.id : "system:" + SYSTEM_COLUMNS.find(system => system.label === card.status)?.key;
  }

  function replaceCard(card) {
    upsertCardInList(card);
    if (state.selectedCard?.id === card.id) state.selectedCard = card;
  }

  async function handleToggleStep(card, step) {
    if (state.busy || !state.canWrite) return;
    const steps = card.steps.map(item => item.id === step.id ? { ...item, completed: !step.completed } : item);
    const contextVersion = state.contextVersion;
    replaceCard({ ...card, steps });
    const payload = await writeCard("step_update", card, { step_id: step.id, completed: !step.completed });
    if (contextVersion !== state.contextVersion) return;
    replaceCard(payload?.card || payload?.current || card);
    if (payload?.card) integration.reconcile([ payload.card ]);
    render();
  }

  async function handleLoadComments(card, page, { quiet = false } = {}) {
    const requestVersion = ++state.commentRequestVersion;
    const current = () => state.selectedCard?.id === card.id && requestVersion === state.commentRequestVersion;
    const previous = state.commentsByCard.get(card.id);
    const comments = new Map(page ? previous?.items.map(item => [ item.id, item ]) : []);
    const through = page || previous?.pageCount || 1;
    let number = page || 1;
    while (number <= through) {
      const payload = await callTool("comment_list", withAccount({ card_id: card.id, page: number }), { quiet, current });
      if (!current()) return;
      state.loadingComments = null;
      if (!Array.isArray(payload?.comments)) break;
      for (const comment of payload.comments) comments.set(comment.id, comment);
      if (!payload.next_page || number === through) {
        state.commentsByCard.set(card.id, { items: [...comments.values()], pageCount: number, nextPage: payload.next_page });
        break;
      }
      if (payload.next_page !== number + 1) break;
      number++;
    }
    render();
  }

  async function writeCard(name, card, changes) {
    const version = state.contextVersion;
    state.listRequestVersion++;
    let failure;
    const payload = await callTool(name, withAccount({ card_id: card.id, expected_revision: card.revision, ...changes }),
      { onError: error => { failure = error; } });
    if (payload?.card || version !== state.contextVersion || !failure) return payload;
    if (![-32009, -32004].includes(failure.code) && !failure.message.startsWith("Timed out")) return null;

    const latest = await callTool("card_show", withAccount({ card_id: card.id }), { quiet: true });
    if (version !== state.contextVersion || !latest?.card) return null;
    replaceCard(latest.card);
    integration.reconcile([ latest.card ]);
    const editor = state.editors.get(card.id);
    if (editor) editor.conflict = latest.card;
    notify("error", failure.code === -32009 ? "This card changed. Review the latest version before saving." : "Check the latest card before trying again.");
    return { current: latest.card };
  }

  function titleField(value, label, submit, cancel) {
    const field = el("textarea", "fz-title-field");
    field.value = value;
    field.rows = 1;
    field.maxLength = 255;
    field.placeholder = "Name it…";
    field.setAttribute("aria-label", label);
    field.addEventListener("keydown", event => {
      if (event.key === "Enter" && !event.isComposing) {
        event.preventDefault();
        submit();
      } else if (event.key === "Escape") {
        event.stopPropagation();
        cancel();
      }
    });
    return field;
  }

  function editCard(card) {
    if (!state.canWrite || !state.editHtmlByCard.has(card.id)) return;
    if (!state.editors.has(card.id)) {
      const save = () => {
        if (state.editors.get(card.id)?.conflict) views.find("key", "save")?.focus();
        else saveCard(state.selectedCard);
      };
      const cancel = () => cancelEdit(card);
      const body = richText.createEditor({
        html: state.editHtmlByCard.get(card.id),
        renderedHtml: card.description_html,
        label: "Edit card description",
        placeholder: "Add some notes, context, or pictures…",
        preview: name => state.previewsByCard.get(card.id)?.find(preview => preview.name === name)?.src,
        onFiles: files => handleUpload(card, files),
        onSubmit: save,
        onCancel: cancel
      });
      state.editors.set(card.id, { original: card, title: titleField(card.title, "Edit card title", save, cancel), body, toolbar: body.toolbar() });
    }
    render();
    root.querySelector(".fizzy-detail").scrollIntoView({ block: "nearest" });
    root.querySelector(".fz-overlay")?.scrollTo(0, 0);
    state.editors.get(card.id).body.field.focus({ preventScroll: true });
  }

  function cancelEdit(card) {
    state.editors.delete(card.id);
    render();
    views.find("key", "edit")?.focus({ preventScroll: true });
  }

  // Only sends what changed, so fixing a title can't touch the description.
  async function saveCard(card) {
    const editor = state.editors.get(card.id);
    if (!editor || state.busy) return;
    const title = editor.title.value.trim();
    const changes = {};
    if (title && title !== editor.original.title) changes.title = title;
    if (editor.body.changed) changes.description = editor.body.value();
    if (!Object.keys(changes).length) return cancelEdit(card);

    const contextVersion = state.contextVersion;
    const submittedTitle = title;
    const submittedBody = editor.body.value();
    const payload = await writeCard("card_update", editor.conflict || editor.original, changes);
    if (contextVersion !== state.contextVersion || !payload?.card) return;
    if ("description" in changes) state.editHtmlByCard.set(card.id, changes.description);
    replaceCard(payload.card);
    integration.reconcile([ payload.card ]);
    const stillSubmittedDraft = state.editors.get(card.id) === editor && editor.title.value.trim() === submittedTitle && editor.body.value() === submittedBody;
    if (stillSubmittedDraft) state.editors.delete(card.id);
    else {
      editor.original = payload.card;
      editor.conflict = null;
    }
    notify("ok", "Saved");
    if (stillSubmittedDraft) views.find("key", "edit")?.focus({ preventScroll: true });
  }

  async function handleUpload(card, files, reply) {
    for (const file of files) await uploadFile(card, file, reply);
  }

  async function uploadFile(card, file, reply) {
    const accountId = state.accountId;
    const editor = reply?.editor || state.editors.get(card.id)?.body;
    const isCurrent = () => editor && state.canWrite && state.accountId === accountId &&
      (reply ? reply.active() : state.editors.get(card.id)?.body === editor);
    if (!isCurrent()) return;
    if (file.size > 10 * 1024 * 1024) return notify("error", "Attachments are limited to 10 MB.");

    try {
      const src = await readFile(file);
      if (!isCurrent()) return;
      const uploaded = await callTool("attachment_create", withAccount({
        board_id: card.board.id,
        filename: file.name,
        content_type: file.type || "application/octet-stream",
        content_base64: src.slice(src.indexOf(",") + 1)
      }));
      if (!uploaded?.embed || !isCurrent()) return;

      const preview = { name: file.name, src, local: true };
      const previewable = /^image\/(?:png|jpeg|webp|gif)$/.test(file.type) && file.size <= 2 * 1024 * 1024;
      if (previewable && !reply) state.previewsByCard.set(card.id, [ ...(state.previewsByCard.get(card.id) || []), preview ]);
      editor.insertEmbed(uploaded.embed, previewable ? preview : { name: file.name });
      notify("ok", reply ? "Attachment ready. Post your reply to keep it." : "Attachment ready. Save changes to keep it.");
    } catch {
      if (state.accountId === accountId) notify("error", "Could not read that file. Attach it in the conversation instead.");
    }
  }

  function readFile(file) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result);
      reader.onerror = () => reject(reader.error);
      reader.readAsDataURL(file);
    });
  }

  // Adding cards

  function draftKey(lane) {
    return state.board.id + ":" + lane;
  }

  function draftCard(lane) {
    const key = draftKey(lane);
    if (!state.cardDrafts.has(key)) {
      const submit = () => handleCreateCard(lane);
      state.cardDrafts.set(key, {
        title: titleField("", "New card title", submit, cancelCompose),
        body: richText.createEditor({ label: "New card description", placeholder: "Add details (optional)", onSubmit: submit, onCancel: cancelCompose })
      });
    }
    return state.cardDrafts.get(key);
  }

  function compose(lane) {
    state.composer = lane;
    render();
    draftCard(lane).title.focus({ preventScroll: true });
  }

  // Keeps what was typed for the next time this lane's form opens.
  function cancelCompose() {
    const lane = state.composer;
    state.composer = null;
    render();
    (views.find("key", "add-card:" + lane) || views.find("key", "add:" + lane) || views.find("key", "add"))?.focus({ preventScroll: true });
  }

  // The form stays open, so a list of cards can be typed one after another.
  async function handleCreateCard(lane) {
    const draft = draftCard(lane);
    const { title, body } = draft;
    if (!state.canWrite || state.busy || !title.value.trim()) return;
    const contextVersion = state.contextVersion;
    const key = draftKey(lane);
    const args = withAccount({
      board_id: state.board.id,
      title: title.value.trim(),
      description: body.isEmpty() ? "" : body.value(),
      ...(lane.startsWith("column:") ? { column_id: lane.slice("column:".length) } : {})
    });
    const payload = await createOnce("card_create", draft, args);
    if (contextVersion !== state.contextVersion || !payload?.card) return;
    state.cards = [ payload.card, ...state.cards.filter(card => card.id !== payload.card.id) ];
    integration.reconcile([ payload.card ]);
    if (title.value.trim() === args.title && (body.isEmpty() ? "" : body.value()) === args.description) state.cardDrafts.delete(key);
    notify("ok", `Added #${payload.card.number}`);
    if (state.composer === lane) draftCard(lane).title.focus({ preventScroll: true });
  }

  async function createOnce(name, draft, args) {
    const input = JSON.stringify(args);
    if (draft.attempt?.input !== input) {
      const key = Array.from(crypto.getRandomValues(new Uint8Array(16)), byte => byte.toString(16).padStart(2, "0")).join("");
      draft.attempt = { input, key };
    }
    const result = await callTool(name, { ...args, idempotency_key: draft.attempt.key }, {
      onError: error => {
        if (error.message.startsWith("Timed out")) notify("error", "No reply from Fizzy. Retry the same draft to check whether it was saved.");
      }
    });
    if (result) draft.attempt = null;
    return result;
  }

  async function handleToggleDisplayMode() {
    const targetMode = state.displayMode === "fullscreen" ? "inline" : "fullscreen";
    if (!state.availableDisplayModes.includes(targetMode)) return;

    try {
      const response = await sendRequest("ui/request-display-mode", { mode: targetMode });
      if (response && typeof response.mode === "string") {
        applyHostContext({ displayMode: response.mode });
        if (state.selectedCard) expectComments(state.selectedCard);
        render();
        if (state.selectedCard) await loadExpectedComments(state.selectedCard);
      }
    } catch (error) {
      state.banner = { kind: "error", text: error.message || "Could not change display mode" };
      render();
    }
  }

  async function handleRefresh() {
    if (state.view === "review") return review.load();
    await refresh(false);
  }

  async function refresh(quiet) {
    const version = state.contextVersion;
    const selection = state.selectionVersion;
    const open = state.selectedCard;
    const current = () => version === state.contextVersion && selection === state.selectionVersion && state.selectedCard?.id === open?.id && !state.draggedCardId;
    if (state.hasList) {
      if (state.found) await searchBoard({ refresh: true, quiet });
      else await loadCards({ quiet });
      if (!current()) return;
    }
    if (open && current()) {
      const payload = await callTool("card_show", withAccount({ card_id: open.id }), { quiet, current });
      if (payload?.card && current() && !state.busy) {
        replaceCard(payload.card);
        integration.reconcile([ payload.card ]);
        if (state.commentsByCard.has(open.id)) await handleLoadComments(open, null, { quiet: true });
      }
    }
    if (current()) render();
  }

  async function sync() {
    const stale = state.syncedAt && Date.now() - state.syncedAt > 10000;
    if (!stale || state.busy || state.draggedCardId || ![ "board", "card" ].includes(state.view)) return;
    state.syncedAt = Date.now();
    await refresh(true);
  }

  window.addEventListener("focus", sync);

  // Fizzy's own single-key shortcuts. In chat the keyboard belongs to the conversation.
  document.addEventListener("keydown", event => {
    const typing = event.target.closest?.("input:not([type=checkbox]), textarea, select, [contenteditable]");
    if (state.displayMode !== "fullscreen" || event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey) return;
    if (event.key === "Escape" && state.selectedCard) return closeCard();
    if (typing || event.shiftKey) return;

    const control = { c: "add-card:system:maybe", e: "edit", d: "done" }[event.key];
    const target = event.key === "f" ? !state.selectedCard && root.querySelector("[name='filter']") : control && views.find("key", control);
    if (!target || target.disabled || target.closest("[inert]")) return;
    event.preventDefault();
    if (event.key === "f") target.focus();
    else target.click();
  });

  async function applyToolResult(toolResult, args = {}) {
    const payload = parseToolPayload(toolResult);
    if (!payload) return;

    if (Array.isArray(payload.accounts) && payload.values) return integration.launch(payload);
    if (payload.metadata && payload.metadata.account_id) setAccountId(payload.metadata.account_id);

    if (payload.card) {
      state.selectionVersion++;
      state.view = "card";
      expectComments(payload.card);
      await showCard(payload);
      await loadExpectedComments(payload.card);
    } else if (payload.board && Array.isArray(payload.columns)) {
      if (state.board?.id !== payload.board.id) resetBoardKeepingFilter();
      state.board = payload.board;
      state.columns = payload.columns;
      state.selectedCard = null;
      state.view = "board";
      render();
      await loadBoard();
    } else if (Array.isArray(payload.cards)) {
      const first = cardPages.decode(payload);
      if (!first) {
        const { known, ...filters } = args;
        const full = await callTool("card_list", withAccount(filters));
        if (full && cardPages.decode(full)) await applyToolResult({ structuredContent: full }, filters);
        return;
      }
      state.hasList = true;
      state.selectionVersion++;
      state.listRequestVersion++;
      state.searchRequestVersion++;
      const boards = new Map(first.cards.filter(card => card.board).map(card => [ card.board.id, card.board ]));
      const { account_id: _account, page: _page, known: _known, ...filters } = args;
      if (first.projection === "compact") filters.projection = "compact";
      state.cards = first.cards;
      state.pages = [ first ];
      state.nextPage = first.next_page || null;
      state.searchNextPage = null;
      state.found = null;
      state.listArguments = filters;
      state.syncedAt = Date.now();
      integration.reconcile(first.cards);
      state.selectedCard = null;
      state.crossBoard = boards.size > 1 || (!filters.board_id && Boolean(payload.next_page));
      if (state.crossBoard || !boards.size && state.board?.id !== filters.board_id) {
        state.board = null;
        state.columns = [];
      }
      state.view = "board";
      if (!state.crossBoard && boards.size === 1 && !boards.has(state.board?.id)) {
        [ state.board ] = boards.values();
        state.columns = [];
      }
      render();
      if (state.board && !state.crossBoard) {
        await ensureColumnsForBoard(state.board.id);
        render();
      }
    }
  }

  function resetBoardKeepingFilter() {
    const { filterQuery } = state;
    resetBoard();
    state.filterQuery = filterQuery;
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

  let toolArguments = {};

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
        pending.reject(Object.assign(new Error(msg.error.message || "Host returned error"), { code: msg.error.code }));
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
          toolArguments = args;
          if (typeof args.account_id === "string" && args.account_id) {
            const changed = state.accountId && args.account_id !== state.accountId;
            setAccountId(args.account_id);
            if (changed) render();
          }
        }
        break;
      }
      case "ui/notifications/tool-result": {
        applyToolResult(msg.params, toolArguments);
        toolArguments = {};
        break;
      }
      case "ui/notifications/tool-cancelled": {
        const reason = msg.params && msg.params.reason;
        notify("error", reason ? `Cancelled: ${reason}` : "Operation cancelled");
        break;
      }
      case "ui/notifications/host-context-changed": {
        applyHostContext(msg.params);
        render();
        break;
      }
      case "ui/resource-teardown": {
        state.platform = null;
        webMcp.dispose();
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

  let width = window.innerWidth;
  window.addEventListener("resize", () => {
    layoutComposer();
    if (window.innerWidth === width) return;
    width = window.innerWidth;
    if (state.displayMode === "fullscreen") render();
  });

  if (typeof ResizeObserver === "function") {
    const observer = new ResizeObserver(scheduleResizeNotification);
    observer.observe(root);
  }

  // Some ChatGPT hosts supply initial widget data through globals only.
  // Prefer the standard result notification, and never replay stale globals.
  function loadInitialOutput() {
    const host = window.openai;
    if (state.view !== "loading" || !host || !host.toolOutput) return;
    applyToolResult({ structuredContent: host.toolOutput, _meta: host.toolResponseMetadata }, host.toolInput || {});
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
