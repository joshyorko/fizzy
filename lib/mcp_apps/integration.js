"use strict";

function createFizzyIntegration({ state, root, render, sendRequest, callTool, applyToolResult, clearAccountData, resetBoard, editCard }) {
  let capabilities = {};
  let accounts = [];
  let boards = [];
  let origin;
  let pendingPath;
  let lastPath;
  let generation = 0;
  let draft;
  let pendingFile;
  let selected = new Map();
  let sharedImages = [];
  let pendingContext;
  let contextVersion = 0;
  let contextWrites = Promise.resolve();
  let restoring = false;
  const host = () => window.openai || {};
  // Host features vary, so a rejected request falls back to the controls already on screen.
  const attempt = action => async event => {
    const node = event.currentTarget;
    node.disabled = true;
    try {
      await action();
    } catch {
      state.banner = { kind: "error", text: "The host couldn't complete that action. Try the inline controls." };
      render();
    } finally {
      node.disabled = false;
    }
  };
  const hostButton = (label, action, options) => button(label, { className: "fz-btn--quiet", ...options, onClick: attempt(action) });

  function reset({ revoke = false } = {}) {
    const withdraw = revoke && (selected.size || sharedImages.length);
    contextVersion++;
    selected.clear();
    sharedImages = [];
    if (withdraw) updateContext(() => true);
    if (state.accountId && state.view !== "loading") pendingContext = null;
    lastPath = null;
    pendingFile = draft = null;
    boards = [];
    generation++;
  }

  function context(value) {
    const insets = value.safeAreaInsets || {};
    for (const edge of ["top", "left", "bottom", "right"]) {
      if (Number.isFinite(insets[edge])) document.documentElement.style.setProperty("--safe-" + edge, Math.max(0, insets[edge]) + "px");
    }
    if (Object.hasOwn(value, "openai/modelContext")) {
      const blocks = value["openai/modelContext"]?.content;
      const content = Array.isArray(blocks) ? blocks : [];
      contextVersion++;
      const references = new Map(content.filter(block => validId(block?._meta?.["fizzy/card"]))
        .map(block => [ block._meta["fizzy/card"], block.text ]));
      const images = content.filter(block => block?.type === "image" && validId(block._meta?.["fizzy/imageCard"]));
      selected = new Map([...selected].filter(([id]) => references.has(id)));
      sharedImages = sharedImages.filter(shared => images.some(image => image.data === shared.data));
      pendingContext = { references, images };
      if (state.accountId) reconcile([]);
    }
    if (value["openai/deepLink"]?.url) navigate(value["openai/deepLink"].url);
  }

  async function launch(payload) {
    clearAccountData();
    state.accountId = null;
    state.canWrite = false;
    accounts = payload.accounts;
    origin = payload.origin;
    root.dataset.compact = String(payload.values.compact === true);
    state.view = "picker";
    render();
    const route = payload.path || pendingPath;
    pendingPath = lastPath = null;
    if (route && route !== "/") return navigate(route);

    const saved = host().widgetState?.fizzy;
    const previous = saved && accounts.some(a => a.id === saved.accountId) ? saved : null;
    const accountId = previous?.accountId || payload.values.account_id || (accounts.length === 1 && accounts[0].id);
    if (!accounts.some(a => a.id === accountId)) return;
    await chooseAccount(accountId);
    if (state.accountId !== accountId) return;
    const boardId = previous ? previous.boardId : payload.values.board_id || (boards.length === 1 && boards[0].id);
    if (!boardId) return;
    restoring = true;
    try {
      if (previous) {
        state.filterQuery = typeof previous.query === "string" ? previous.query.slice(0, 120) : "";
      }
      if (!await chooseBoard(boardId, state.filterQuery)) return;
      if (typeof previous?.lane === "string") state.laneFilter = previous.lane;
      if (previous?.cardId && state.accountId === accountId) await chooseCard(previous.cardId, boardId);
      if (previous && state.accountId === accountId) requestAnimationFrame(() => {
        window.scrollTo(0, Number(previous.y) || 0);
        const board = root.querySelector(".fizzy-kanban");
        if (board) board.scrollLeft = Number(previous.x) || 0;
      });
    } finally {
      restoring = false;
      remember();
    }
  }

  async function chooseAccount(id) {
    clearAccountData();
    state.accountId = id;
    state.view = "picker";
    render();
    if (!id) return;
    const version = generation;
    let page = 1;
    reconcile([]);
    do {
      const result = await callTool("board_list", { account_id: id, page, limit: 50 });
      if (version !== generation || !result) return;
      boards.push(...result.boards);
      page = result.next_page;
    } while (page && page <= 20);
    render();
  }

  async function chooseBoard(id, query = "") {
    const version = ++generation;
    resetBoard();
    state.filterQuery = query;
    state.view = "picker";
    pendingFile = draft = null;
    const result = await callTool("board_show", { account_id: state.accountId, board_id: id });
    if (!result || version !== generation) return false;
    await applyToolResult({ structuredContent: result });
    return version === generation;
  }

  async function chooseCard(id, boardId) {
    const version = generation;
    const result = await callTool("card_show", { account_id: state.accountId, card_id: id });
    if (!result || generation !== version || (boardId && result.card.board.id !== boardId)) return;
    if (!boardId && !await chooseBoard(result.card.board.id)) return;
    if (state.board?.id === result.card.board.id) {
      await applyToolResult({ structuredContent: result });
    }
  }

  async function navigate(url) {
    if (!url || typeof url !== "string") return;
    if (!accounts.length) { pendingPath = url; return; }
    const path = origin && url.startsWith(origin + "/") ? url.slice(origin.length) : url;
    const match = /^\/(\d+)\/(boards|cards)\/([a-z0-9]+)$/.exec(path);
    const account = match && accounts.find(a => a.external_account_id === match[1]);
    if (!account || (match[2] === "cards" && !/^[1-9]\d*$/.test(match[3]))) {
      state.banner = { kind: "error", text: "That Fizzy link is unavailable." };
      render();
      return;
    }
    if (lastPath === path) return;
    lastPath = path;
    await chooseAccount(account.id);
    if (state.accountId !== account.id) return;
    if (match[2] === "cards") await chooseCard(match[3]);
    else await chooseBoard(match[3]);
    lastPath = null;
  }

  function remember() {
    if (restoring || !state.accountId || !state.board || typeof host().setWidgetState !== "function") return;
    const sensitive = /https?:|[?&](?:sig|token|key)=|data:|bearer |fizzy_(?:pat|at)_/i;
    const saved = { accountId: state.accountId, boardId: state.board.id, cardId: state.selectedCard?.id,
      query: sensitive.test(state.filterQuery) ? "" : state.filterQuery.slice(0, 120), lane: state.laneFilter, y: window.scrollY,
      x: root.querySelector(".fizzy-kanban")?.scrollLeft || 0 };
    try { host().setWidgetState({ fizzy: saved }); } catch { /* Storage is optional. */ }
  }

  let saveTimer;
  function scheduleSave() {
    clearTimeout(saveTimer);
    saveTimer = setTimeout(remember, 180);
  }
  window.addEventListener("scroll", scheduleSave, true);
  root.addEventListener("input", scheduleSave);

  function switcher(title) {
    if (!accounts.length || state.view === "picker") return null;
    const change = button(title, { className: "fz-switcher", onClick: () => {
      state.view = "picker";
      state.selectedCard = null;
      render();
    } });
    change.dataset.key = "switcher";
    change.title = "Switch board";
    change.append(icon("caret-down"), el("span", "fz-switcher__hint", "Switch board"));
    return change;
  }

  function picker() {
    const panel = el("main", "fizzy-picker");
    const heading = el("div", "fz-picker__heading", el("h2", null, "Choose a board"));
    if (accounts.length > 1) heading.append(accountSelect());
    else if (accounts.length) heading.append(el("span", "fz-muted", accounts[0].name));
    if (state.board) heading.append(button("Back to " + state.board.name, { icon: "arrow-left", className: "fz-btn--quiet", onClick: () => { state.view = "board"; render(); } }));

    const choices = el("div", "fz-picker__boards", ...boards.map(board => {
      const choice = button(board.name, { icon: "board", className: "fz-picker__board", disabled: state.busy, onClick: () => chooseBoard(board.id) });
      if (!board.all_access) choice.append(Object.assign(icon("lock"), { title: "Private board" }));
      if (board.id === state.board?.id) choice.append(icon("check"));
      return choice;
    }));
    panel.append(heading);
    if (boards.length > 8) panel.append(boardSearch(choices));
    panel.append(choices);
    if (!accounts.length) panel.append(el("p", "fizzy-empty", "No active accounts available."));
    else if (state.busy) panel.append(el("p", "fizzy-empty", "Loading boards…"));
    else if (state.accountId && !boards.length) panel.append(el("p", "fizzy-empty", "No accessible boards."));
    return panel;
  }

  function accountSelect() {
    const select = el("select", "fz-select");
    select.setAttribute("aria-label", "Account");
    select.add(new Option("Choose an account", ""));
    for (const account of accounts) select.add(new Option(account.name, account.id));
    select.value = state.accountId || "";
    select.disabled = state.busy;
    select.addEventListener("change", () => chooseAccount(select.value));
    return select;
  }

  function boardSearch(choices) {
    const field = el("input", "fz-search__input");
    field.type = "search";
    field.placeholder = "Find a board…";
    field.setAttribute("aria-label", "Find a board");
    field.dataset.key = "board-search";
    const empty = el("p", "fizzy-empty", "No matching boards");
    empty.hidden = true;
    field.addEventListener("input", () => {
      const query = field.value.trim().toLowerCase();
      for (const choice of choices.children) choice.hidden = !choice.textContent.toLowerCase().includes(query);
      empty.hidden = Boolean(choices.querySelector("button:not([hidden])"));
    });
    return el("div", null, el("label", "fz-search", icon("search"), field), empty);
  }

  function review() {
    if (!draft) return null;
    const text = el("textarea", "fz-draft__text", draft);
    text.dataset.key = "draft";
    text.setAttribute("aria-label", "Review draft");
    text.addEventListener("input", () => { draft = text.value; });
    const row = el("div", "fz-row");
    if (canDraft()) {
      for (const target of [ "active", "new" ]) {
        row.append(hostButton(target === "new" ? "Draft in new chat" : "Draft in this chat", async () => {
          const response = await sendRequest("ui/message", { role: "user", content: [{ type: "text", text: text.value }],
            _meta: { "openai/message": { target, send: false } } });
          if (!response?.isError) draft = null;
          render();
        }, { className: target === "active" ? "btn--link" : "" }));
      }
    }
    row.append(hostButton("Copy draft", async () => {
      text.select();
      if (navigator.clipboard?.writeText) await navigator.clipboard.writeText(text.value);
    }), hostButton("Close draft", () => { draft = null; render(); }));
    return el("section", "fz-draft", text, row);
  }

  const canDraft = () => capabilities.experimental?.["openai/message"] && capabilities.message?.text;

  function propose(text) {
    draft = text;
    render();
    root.querySelector("[aria-label='Review draft']")?.focus();
  }

  // Cards the person has handed to the conversation, with the next thing they'd want to do about them.
  function tray() {
    if (!selected.size) return null;
    const references = () => [...selected.values()].map(block => "- " + block._meta["openai/title"] + "\n  " + block.text.split("\n").at(-1)).join("\n");
    return el("aside", "fz-tray", icon("check-circle"),
      el("strong", null, selected.size === 1 ? "1 card in this chat" : selected.size + " cards in this chat"),
      hostButton("Ask about " + (selected.size === 1 ? "it" : "them"), () => propose("Look at these Fizzy cards and tell me what to do next:\n" + references()), { className: "btn--link" }),
      hostButton("Clear selection", () => updateContext(next => next.clear())));
  }

  function rendered() {
    if (!state.busy) scheduleSave();
  }

  function queueContext(action) {
    const version = contextVersion;
    const current = () => version === contextVersion;
    const task = contextWrites.then(() => current() && action(current));
    contextWrites = task.catch(() => {
      if (current()) {
        state.banner = { kind: "error", text: "Chat context could not be updated. Try again." };
        render();
      }
    });
    return contextWrites;
  }

  function updateContext(change) {
    return queueContext(async current => {
      const next = new Map(selected);
      const images = sharedImages.slice();
      if (change(next, images) === false) return;
      const content = [ ...next.values(), ...images ];
      const response = await sendRequest("ui/update-model-context", { content });
      if (!current()) return;
      if (response?.isError) throw new Error();
      selected = next;
      sharedImages = images;
      render();
    });
  }

  // Enough for the model to reason about the card without another lookup, and nothing it can't already read.
  function describe(card) {
    const people = (card.assignees || []).map(person => person.name).join(", ");
    const open = (card.steps || []).filter(step => !step.completed).map(step => step.content.slice(0, 80));
    return [
      title(card) + " · " + card.status,
      people && "Assigned to " + people,
      card.tags?.length && "Tags: " + card.tags.join(" "),
      card.step_count && "Steps: " + card.completed_step_count + "/" + card.step_count,
      open.length && "Open steps: " + open.slice(0, 5).join("; "),
      (card.description || "").replace(/\s+/g, " ").slice(0, 160),
      uri(card)
    ].filter(Boolean).join("\n");
  }

  const title = card => "#" + card.number + " " + card.title.slice(0, 100);
  const uri = card => "fizzy://accounts/" + state.accountId + "/cards/" + card.id;

  function cardBlock(card) {
    const account = accounts.find(item => item.id === state.accountId);
    const board = card.board || state.board;
    const group = [ "Fizzy", account?.name, board?.name ].filter(value => typeof value === "string" && value.trim()).join(" · ");
    const previews = state.previewsByCard.get(card.id) || [];
    const description = [ card.status, card.assignees?.map(person => person.name).join(", "),
      previews.length && `${previews.length} image ${previews.length === 1 ? "preview" : "previews"} in Fizzy` ].filter(Boolean).join(" · ");
    return { type: "text", text: describe(card), _meta: {
      "openai/group": { title: group || "Fizzy cards" },
      "openai/title": title(card),
      "openai/description": description || "Fizzy card details",
      "fizzy/card": card.id
    } };
  }

  function validId(id) {
    return typeof id === "string" && id.length > 0 && id.length <= 128;
  }

  function reconcile(cards, { verify = false } = {}) {
    if (!state.accountId || !capabilities.updateModelContext) return;
    if (pendingContext) {
      const pending = pendingContext;
      pendingContext = null;
      queueContext(async current => {
        const account = state.accountId;
        const authorized = new Map(cards.map(card => [ card.id, card ]));
        const ids = new Set([ ...pending.references.keys(), ...pending.images.map(block => block._meta["fizzy/imageCard"]) ]);
        for (const id of ids) {
          const images = pending.images.filter(block => block._meta["fizzy/imageCard"] === id);
          if (selected.has(id) && !images.length) continue;
          let card = authorized.get(id);
          if (!card || images.length) {
            const payload = await callTool("card_show", { account_id: account, card_id: id }, { quiet: true, current });
            if (!current()) return;
            if (payload?.metadata?.account_id !== account || payload.card?.id !== id) continue;
            card = payload.card;
          }
          if (pending.references.has(id) && capabilities.updateModelContext.text) selected.set(id, cardBlock(card));
          if (capabilities.updateModelContext.image) {
            for (const preview of state.previewsByCard.get(id) || []) {
              const block = imageBlock(preview, id);
              if (images.some(image => image.data === block.data && image.mimeType === block.mimeType) &&
                  !sharedImages.some(image => image.data === block.data)) sharedImages.push(block);
            }
          }
        }
        if (!current()) return;
        const changed = [...pending.references].some(([ id, text ]) => !selected.has(id) || selected.get(id).text !== text);
        if (changed || sharedImages.length !== pending.images.length) {
          updateContext(() => true);
        }
        render();
      });
    }
    if (verify && selected.size) {
      const missing = [...selected.keys()].filter(id => !cards.some(card => card.id === id));
      for (const id of missing) {
        queueContext(async current => {
          if (!selected.has(id)) return;
          const result = await callTool("card_show", { account_id: state.accountId, card_id: id }, { quiet: true, current });
          if (current() && result?.card?.id === id) reconcile([ result.card ]);
        });
      }
    }
    if (!cards.length) return;
    return updateContext(next => {
      let changed = false;
      for (const card of cards) {
        if (!next.has(card.id)) continue;
        const block = cardBlock(card);
        if (next.get(card.id).text !== block.text) {
          next.set(card.id, block);
          changed = true;
        }
      }
      return changed;
    });
  }

  function forget(id) {
    if (!selected.delete(id) && !sharedImages.some(block => block._meta["fizzy/imageCard"] === id)) return;
    sharedImages = sharedImages.filter(block => block._meta["fizzy/imageCard"] !== id);
    contextVersion++;
    updateContext(() => true);
    render();
  }

  function select(card, { compact = true } = {}) {
    if (!capabilities.updateModelContext?.text || !state.accountId) return null;
    const checked = selected.has(card.id);
    const label = (checked ? "Remove #" + card.number + " from chat" : "Add #" + card.number + " to chat");
    const toggle = hostButton(compact ? label : checked ? "In this chat" : "Add to chat", () => updateContext(next => {
      if (next.has(card.id)) next.delete(card.id);
      else next.set(card.id, cardBlock(card));
    }), { icon: checked ? "check" : "add", compact, className: compact ? "fz-attach" : "fz-btn--quiet", disabled: state.busy });
    toggle.dataset.key = "attach:" + card.id;
    toggle.setAttribute("aria-pressed", String(checked));
    return toggle;
  }

  function actions(card) {
    const row = el("section", "fz-ask");
    row.setAttribute("aria-label", "Hand to chat");
    const prompts = {
      "Work on this card": "Work on Fizzy card " + title(card) + ". Read it first, then tell me your plan.",
      "Break into steps": "Break Fizzy card " + title(card) + " into short checklist steps. Show me the list before you add it to the card.",
      "Summarize": "Summarize Fizzy card " + title(card) + ", including its comments and what is still open."
    };
    const attach = select(card, { compact: false });
    if (attach) row.append(attach);
    for (const [ label, prompt ] of Object.entries(prompts)) row.append(hostButton(label, () => propose(prompt + "\n" + uri(card))));
    row.append(...links(card));
    return row;
  }

  function links(card) {
    const nodes = [];
    if (origin && accounts.some(account => account.id === state.accountId && card.url === origin + "/" + account.external_account_id + "/cards/" + card.number)) {
      const link = el("a", "btn fz-btn fz-btn--quiet", icon("share"), el("span", null, "Open in Fizzy"));
      link.href = card.url;
      link.rel = "noopener noreferrer";
      link.target = "_blank";
      if (capabilities.openLinks) link.addEventListener("click", event => {
        event.preventDefault();
        sendRequest("ui/open-link", { url: link.href }).catch(() => propose(link.href));
      });
      nodes.push(link);
    }
    if (typeof host().requestModal === "function" && state.displayMode !== "fullscreen") {
      nodes.push(button("Open card editor", { icon: "maximize", compact: true, onClick: async () => {
        try {
          await host().requestModal({ params: { account_id: state.accountId, card_id: card.id } });
        } catch {
          editCard(card);
        }
      } }));
    }
    return nodes;
  }

  function imageBlock(preview, id) {
    const [ header, data ] = preview.src.split(",");
    const card = state.selectedCard?.id === id ? state.selectedCard : null;
    const attached = selected.get(id);
    const account = accounts.find(item => item.id === state.accountId);
    const group = attached?._meta?.["openai/group"]?.title ||
      [ "Fizzy", account?.name, card?.board?.name || state.board?.name ].filter(value => typeof value === "string" && value.trim()).join(" · ");
    const cardTitle = attached?._meta?.["openai/title"] || (card ? title(card) : "Fizzy card");
    return { type: "image", mimeType: header.slice(5, -7), data, _meta: {
      "openai/group": { title: group || "Fizzy cards" },
      "openai/title": `${cardTitle} · ${preview.name || "Image attachment"}`,
      "openai/description": `Explicitly shared image attachment preview from ${cardTitle}.`,
      "fizzy/imageCard": id
    } };
  }

  function image(preview) {
    if (!capabilities.updateModelContext?.image) return null;
    const id = state.selectedCard.id;
    return hostButton("Share in chat", () => updateContext((_next, images) => {
      const block = imageBlock(preview, id);
      if (images.some(image => image.data === block.data)) return false;
      images.push(block);
    }));
  }

  function library(card, { editor, active } = {}) {
    if (!host().selectFiles || !host().getFileDownloadUrl) return [];
    const version = generation;
    const accountId = state.accountId;
    const boardId = card.board?.id;
    const scoped = () => version === generation && state.accountId === accountId && state.board?.id === boardId &&
      state.selectedCard?.id === card.id && card.board?.id === boardId &&
      (!editor || (typeof active === "function" && active()));
    const nodes = [ hostButton("Choose from Library", async () => {
      const [ file ] = await host().selectFiles() || [];
      if (!scoped() || !file?.fileId) return;
      pendingFile = { cardId: card.id, accountId, boardId, editor, active, file };
      render();
    }) ];
    if (pendingFile?.cardId !== card.id || pendingFile.accountId !== accountId || pendingFile.boardId !== boardId ||
        pendingFile.editor !== editor || pendingFile.active !== active) return nodes;

    const { file } = pendingFile;
    nodes.push(hostButton("Attach " + file.fileName, async () => {
      if (!scoped()) return;
      const { downloadUrl } = await host().getFileDownloadUrl({ fileId: file.fileId });
      if (!scoped() || !state.canWrite || !downloadUrl) return;
      pendingFile = null;
      const upload = await callTool("attachment_create", {
        account_id: accountId, board_id: boardId,
        file: { file_id: file.fileId, download_url: downloadUrl, file_name: file.fileName, mime_type: file.mimeType }
      });
      if (upload?.embed && scoped()) {
        const preview = { name: file.fileName, mimeType: file.mimeType };
        if (editor) editor.insertEmbed(upload.embed, preview);
        else state.editors.get(card.id)?.body.insertEmbed(upload.embed, preview);
        state.banner = { kind: "ok", text: editor ? "Attachment ready. Post your reply to keep it." : "Attachment ready. Save changes to keep it." };
        render();
      }
    }, { className: "btn--link" }), hostButton("Cancel attachment", () => { pendingFile = null; render(); }));
    return nodes;
  }

  return { context, reset, launch, navigate, rendered, picker, switcher, review, tray, actions, image, select, library, reconcile, forget,
    capabilities(value) { capabilities = value; } };
}
