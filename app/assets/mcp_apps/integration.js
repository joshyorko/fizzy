"use strict";

function createFizzyIntegration({ state, root, el, icon, render, sendRequest, callTool, applyToolResult, clearAccountData }) {

  let capabilities = {};
  let accounts = [];
  let boards = [];
  let origin;
  let pendingPath;
  let lastPath;
  let generation = 0;
  let review;
  let pendingFile;
  let selected = new Map();
  let sharing = false;
  let restoring = false;
  const host = () => window.openai || {};
  const button = (label, action) => {
    const node = el("button", "fizzy-btn", label);
    node.type = "button";
    node.addEventListener("click", async () => {
      node.disabled = true;
      try {
        await action();
      } catch {
        state.banner = { kind: "error", text: "The host couldn't complete that action. Try the inline controls." };
        render();
      } finally {
        node.disabled = false;
      }
    });
    return node;
  };

  function reset() {
    selected.clear();
    lastPath = null;
    pendingFile = review = null;
    boards = [];
    generation++;
  }

  function context(value) {
    const insets = value.safeAreaInsets || {};
    for (const edge of ["top", "left", "bottom", "right"]) {
      if (Number.isFinite(insets[edge])) root.style.setProperty("--safe-" + edge, Math.max(0, insets[edge]) + "px");
    }
    if (Object.hasOwn(value, "openai/modelContext")) {
      const blocks = value["openai/modelContext"]?.content || [];
      const keys = new Set(blocks.map(block => block._meta?.["fizzy/card"]).filter(Boolean));
      selected = new Map([...selected].filter(([id]) => keys.has(id)));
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
    const accountId = previous?.accountId || payload.values.account_id || (accounts.length === 1 ? accounts[0].id : null);
    if (!accounts.some(a => a.id === accountId)) return;
    await chooseAccount(accountId);
    if (state.accountId !== accountId) return;
    const boardId = previous ? previous.boardId : payload.values.board_id;
    if (!boardId) return;
    restoring = true;
    try {
      if (previous) {
        state.filterQuery = typeof previous.query === "string" ? previous.query.slice(0, 120) : "";
        state.filterStatus = typeof previous.status === "string" ? previous.status : "all";
      }
      if (!await chooseBoard(boardId)) return;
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
    do {
      const result = await callTool("board_list", { account_id: id, page, limit: 50 });
      if (version !== generation || !result) return;
      boards.push(...result.boards);
      page = result.next_page;
    } while (page && page <= 20);
    render();
  }

  async function chooseBoard(id) {
    const version = ++generation;
    state.contextVersion++;
    state.selectedCard = null;
    state.composer = null;
    state.editingId = null;
    state.listLimit = 5;
    if (!restoring) {
      state.filterQuery = "";
      state.filterStatus = "all";
    }
    state.cards = [];
    state.board = null;
    state.view = "picker";
    pendingFile = review = null;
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
      state.selectedCard = result.card;
      state.view = "card";
      render();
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
      query: sensitive.test(state.filterQuery) ? "" : state.filterQuery.slice(0, 120), status: sensitive.test(state.filterStatus) ? "all" : state.filterStatus, y: window.scrollY,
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

  function picker(label, items, value, change) {
    const field = el("label", "fizzy-picker__field", label);
    const select = el("select", "fizzy-select");
    select.setAttribute("aria-label", label);
    select.add(new Option("Choose " + label.toLowerCase(), ""));
    for (const item of items) select.add(new Option(item.name, item.id));
    select.value = value || "";
    select.disabled = state.busy || !items.length;
    select.addEventListener("change", () => change(select.value));
    field.append(select);
    return field;
  }

  function header(actions) {
    if (accounts.length && state.view !== "picker") {
      const change = button("Switch board", () => { state.view = "picker"; state.banner = null; render(); });
      change.title = "Switch board";
      change.classList.add("fz-switch");
      change.prepend(icon("grid"));
      actions.prepend(change);
    }
    if (selected.size) actions.append(button("Clear selection (" + selected.size + ")", () => updateContext(new Map())));
  }

  function renderWorkspace() {
    if (state.view === "picker") {
      const panel = el("section", "fizzy-picker");
      const heading = el("div", "fizzy-picker__heading");
      heading.append(el("h2", null, "Choose a board"));
      if (accounts.length > 1) heading.append(picker("Account", accounts, state.accountId, chooseAccount));
      else if (accounts.length) heading.append(el("span", null, accounts[0].name));
      if (state.board) heading.append(button("Back to board", () => { state.view = "board"; render(); }));
      panel.append(heading);
      const choices = el("div", "fizzy-choices");
      for (const board of boards) {
        const choice = button("", () => chooseBoard(board.id));
        choice.classList.add("fizzy-choice");
        choice.disabled = state.busy;
        choice.append(icon("board"), el("span", null, board.name), icon(state.board?.id === board.id ? "check" : "arrow-right"));
        choices.append(choice);
      }
      if (boards.length > 6) {
        const search = el("input", "fizzy-search");
        search.type = "search";
        search.placeholder = "Find a board";
        search.setAttribute("aria-label", "Find a board");
        const empty = el("p", "fizzy-empty", "No matching boards");
        empty.hidden = true;
        search.addEventListener("input", () => {
          const query = search.value.trim().toLowerCase();
          for (const choice of choices.children) choice.hidden = !choice.textContent.toLowerCase().includes(query);
          empty.hidden = !!choices.querySelector("button:not([hidden])");
        });
        panel.append(search, empty);
      }
      panel.append(choices);
      if (!accounts.length) panel.append(el("p", null, "No active accounts available."));
      else if (state.busy) panel.append(el("p", "fizzy-empty", "Loading…"));
      else if (state.accountId && !boards.length && !state.banner) panel.append(el("p", "fizzy-empty", "No accessible boards."));
      root.append(panel);
    }
    if (review) {
      const draft = el("section", "fizzy-draft-review");
      const text = el("textarea", "fizzy-editor");
      text.setAttribute("aria-label", "Review draft");
      text.value = review;
      text.addEventListener("input", () => { review = text.value; });
      draft.append(text);
      if (capabilities.experimental?.["openai/message"] && capabilities.message?.text) {
        for (const target of ["active", "new"]) {
          draft.append(button(target === "new" ? "Draft in new chat" : "Draft in this chat", async () => {
            const response = await sendRequest("ui/message", { role: "user", content: [{ type: "text", text: text.value }],
              _meta: { "openai/message": { target, send: false } } });
            if (!response?.isError) review = null;
            render();
          }));
        }
      }
      draft.append(button("Copy draft", async () => {
        text.select();
        if (navigator.clipboard?.writeText) await navigator.clipboard.writeText(text.value);
      }), button("Close draft", () => { review = null; render(); }));
      root.append(draft);
    }
    if (!state.busy) scheduleSave();
  }

  async function updateContext(next, image) {
    if (sharing) return;
    const version = generation;
    sharing = true;
    try {
      const content = [...next.values()];
      if (image) content.push(image);
      const response = await sendRequest("ui/update-model-context", { content });
      if (response?.isError) throw new Error();
      if (version === generation) selected = next;
    } finally {
      sharing = false;
      render();
    }
  }

  function select(container, card) {
    if (!capabilities.updateModelContext?.text || !state.accountId) return;
    const checked = selected.has(card.id);
    const label = "#" + card.number + " " + card.title.slice(0, 100);
    const toggle = button((checked ? "Detach #" : "Attach #") + card.number, () => {
      const next = new Map(selected);
      if (checked) next.delete(card.id);
      else next.set(card.id, {
        type: "text", text: label + " · " + card.status + "\n" + (card.description || "").slice(0, 160) +
          "\nfizzy://accounts/" + state.accountId + "/cards/" + card.id,
        _meta: { "openai/title": label, "fizzy/card": card.id }
      });
      return updateContext(next);
    });
    toggle.setAttribute("aria-pressed", String(checked));
    const name = toggle.textContent;
    toggle.setAttribute("aria-label", name);
    toggle.title = name + (checked ? " from chat" : " to chat");
    toggle.classList.add("fizzy-attach");
    toggle.replaceChildren(icon(checked ? "check" : "attachment"));
    container.append(toggle);
  }

  function actions(detail, card) {
    const row = el("div", "fizzy-actions");
    select(row, card);
    for (const action of ["Work on this card", "Break into steps", "Summarize"]) {
      row.append(button(action, () => {
        review = action + ": #" + card.number + " " + card.title + "\nfizzy://accounts/" + state.accountId + "/cards/" + card.id;
        render();
        root.querySelector("[aria-label='Review draft']")?.focus();
      }));
    }
    if (origin && card.url?.startsWith(origin + "/") && accounts.some(a => a.id === state.accountId &&
        card.url === origin + "/" + a.external_account_id + "/cards/" + card.number)) {
      const link = el("a", "fizzy-btn", "Open in Fizzy");
      link.href = card.url;
      link.rel = "noopener noreferrer";
      link.target = "_blank";
      if (capabilities.openLinks) link.addEventListener("click", event => {
        event.preventDefault();
        sendRequest("ui/open-link", { url: link.href }).catch(() => { review = link.href; render(); });
      });
      row.append(link);
    }
    if (typeof host().requestModal === "function") {
      row.append(button("Open card editor", async () => {
        try {
          await host().requestModal({ params: { account_id: state.accountId, card_id: card.id } });
        } catch {
          state.editingId = card.id;
          render();
          root.querySelector(".fizzy-detail .fizzy-editor")?.focus();
        }
      }));
    }
    detail.append(row);
  }

  function image(container, preview) {
    if (!capabilities.updateModelContext?.image) return;
    container.append(button("Share " + (preview.name || "image") + " in chat", () => {
      const [header, data] = preview.src.split(",");
      return updateContext(selected, { type: "image", mimeType: header.slice(5, -7), data });
    }));
  }

  function library(container, card, editor) {
    if (!host().selectFiles || !host().getFileDownloadUrl) return;
    const version = generation;
    container.append(button("Choose from Library", async () => {
      const [file] = await host().selectFiles() || [];
      if (version !== generation || state.selectedCard?.id !== card.id || !file?.fileId) return;
      pendingFile = { cardId: card.id, file };
      render();
    }));
    if (pendingFile?.cardId !== card.id) return;
    const file = pendingFile.file;
    container.append(button("Attach " + file.fileName, async () => {
      const { downloadUrl } = await host().getFileDownloadUrl({ fileId: file.fileId });
      if (version !== generation || !state.canWrite || state.selectedCard?.id !== card.id || !downloadUrl) return;
      pendingFile = null;
      const upload = await callTool("attachment_create", {
        account_id: state.accountId, board_id: card.board.id,
        file: { file_id: file.fileId, download_url: downloadUrl, file_name: file.fileName, mime_type: file.mimeType }
      });
      if (upload?.embed && generation === version) {
        state.descriptionDraftByCard.set(card.id, (state.descriptionDraftByCard.get(card.id) ?? editor.value()) + "\n" + upload.embed);
        state.banner = { kind: "ok", text: "Attachment ready. Save the description to attach it." };
        render();
      }
    }), button("Cancel attachment", () => { pendingFile = null; render(); }));
  }

  return { context, reset, launch, navigate, renderWorkspace, header, actions, image, select, library,
    capabilities(value) { capabilities = value; } };
}
