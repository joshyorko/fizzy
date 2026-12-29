"use strict";

function createFizzyReview({ state, render, callTool, withAccount, applyToolResult, controls, notify, refresh }) {
  const roles = { decision: "Needs a decision", recheck: "Recheck", waiting: "Waiting", in_progress: "In progress" };
  const actions = { review: "Review", hand_back: "Hand back", complete: "Complete" };
  // Bind the grant's item to this exact card_show response, never a list row or a later revision.
  const pendingItems = new WeakMap();
  let queue, editing, after, receipt, configuring, cardReceipt;
  let generation = 0;

  function reset() {
    generation++;
    state.returnReview = false;
    queue = editing = after = receipt = configuring = cardReceipt = null;
  }

  function remember(card, item) {
    if (item && item.card_id === card.id && item.revision === card.revision) {
      pendingItems.set(card, { ...item, number: card.number });
    }
  }

  function pending(card) {
    if (state.canReview && state.canWrite && card?.column) return pendingItems.get(card);
  }

  function forCard(card) {
    if (!state.canReview) return;
    const item = pending(card);
    if (item) {
      const buttons = el("div", "fz-row", el("strong", null, "Pending review"));
      const panel = el("section", "fz-card-review", buttons);
      addDecisions(item, buttons, panel);
      return panel;
    }
    if (cardReceipt?.selection === state.selectionVersion && cardReceipt.cardId === card.id) {
      return receiptView(cardReceipt.receipt);
    }
  }

  function request(name, args, { current = () => state.view === "review", onError } = {}) {
    const version = generation;
    return callTool(name, withAccount({ board_id: state.board.id, ...args }), {
      current: () => version === generation && current(), onError
    });
  }

  async function load({ page = 1, reviewed = false } = {}) {
    state.view = "review";
    const result = await request("review_queue", { page, reviewed });
    if (state.view !== "review") return;
    queue = result ? { ...result, reviewed } : null;
    if (result && !result.enabled) configuring = {};
    render();
  }

  function leave() {
    reset();
    state.view = "board";
    render();
    document.querySelector("[data-key='review']")?.focus();
  }

  function trigger() {
    const open = button("Review queue", { icon: "check-circle", compact: window.innerWidth < 640 || state.displayMode === "inline",
      disabled: state.busy, onClick: () => load() });
    open.dataset.key = "review";
    return open;
  }

  function action(label, onClick, primary = false) {
    return button(label, { onClick, disabled: state.busy, className: primary ? "btn--link" : "fz-btn--quiet" });
  }

  function panel() {
    const main = el("main", "fz-queue");
    main.dataset.scroll = "review";
    const bar = el("div", "fz-row", action("Back to board", leave), el("h2", null, "Review queue"));
    main.append(bar);
    if (!queue) {
      main.append(el("p", "fz-muted", state.busy ? "Loading reviews…" : "The queue is unavailable."));
      return main;
    }
    if (configuring) {
      main.append(settings());
      return main;
    }
    bar.append(action("Refresh queue", () => load(queue)));
    bar.append(action(queue.reviewed ? "Pending" : "Receipts", () => load({ reviewed: !queue.reviewed })));
    if (state.canWrite) {
      bar.append(action("Columns", () => { configuring = { ...queue.columns }; render(); }),
        action(after ? "Continue recovery" : "Recover missed activity", recover));
    }
    if (receipt && !queue.reviewed) main.append(receiptView(receipt));
    if (!queue.items.length) main.append(el("p", "fizzy-empty", queue.reviewed ? "No receipts yet." : "No pending reviews."));
    for (const item of queue.items) main.append(row(item));
    const pages = el("div", "fz-row");
    if (queue.page > 1) pages.append(action("Previous", () => load({ page: queue.page - 1, reviewed: queue.reviewed })));
    if (queue.next_page) pages.append(action("Next page", () => load({ page: queue.next_page, reviewed: queue.reviewed })));
    main.append(pages);
    return main;
  }

  function settings() {
    if (!state.canWrite) return el("p", "fz-muted", "A write grant is required to set up a review queue.");
    const fields = el("div", "fz-queue__form",
      el("p", null, "Choose four different columns on " + state.board.name + ". Only new activity from other people enters your queue. Nothing is posted automatically."));
    for (const [ key, label ] of Object.entries(roles)) {
      const select = el("select", "fz-select");
      select.setAttribute("aria-label", label);
      select.add(new Option("Choose a column", ""));
      for (const column of state.columns) select.add(new Option(column.name, column.id));
      select.value = configuring[key] || "";
      select.disabled = state.busy;
      select.addEventListener("change", () => { configuring[key] = select.value; });
      fields.append(el("label", null, label, select));
    }
    const buttons = el("div", "fz-row", action("Save queue", () => configure(true), true));
    if (queue.enabled) buttons.append(action("Cancel", () => { configuring = null; render(); }), action("Disable queue", () => configure(false)));
    fields.append(buttons);
    return fields;
  }

  async function configure(enabled) {
    const ids = Object.keys(roles).map(key => configuring[key]);
    if (enabled && (ids.some(id => !id) || new Set(ids).size !== ids.length)) return notify("error", "Choose four different board columns.");
    const saved = await request("review_configure", enabled ? { columns: configuring } : { enabled: false });
    if (!saved) return;
    reset();
    await load();
  }

  async function recover() {
    const result = await request("review_reconcile", after ? { after } : {});
    if (!result) return;
    after = result.next_event_id;
    await load();
    notify("ok", after ? "More activity is available." : "Activity checked.");
  }

  function row(item) {
    const owner = item.owners.map(person => person.name).join(", ") || "Unassigned";
    const column = state.columns.find(column => column.id === item.column_id);
    const heading = el("h3", null, "#" + item.number + " " + item.title);
    const view = el("article", "fz-queue__card", heading,
      el("p", "fz-muted", [ column ? column.name : null, item.owners.length ? "Assigned to " + owner : owner ].filter(Boolean).join(" · ")),
      item.requested_decision !== item.title && el("p", null, item.requested_decision),
      el("p", "fz-muted", item.creator.name, " · ", item.activity, " · ", new Date(item.updated_at).toLocaleString()));
    const buttons = el("div", "fz-row", action(item.receipt ? "Open card" : "Open evidence", () => open(item)));
    if (item.receipt) view.append(receiptView(item.receipt));
    else if (state.canWrite) buttons.append(action("Draft reply", () => open(item, true)));
    view.append(buttons);
    if (!item.receipt && state.canWrite) addDecisions(item, buttons, view);
    return view;
  }

  function addDecisions(item, buttons, panel) {
    for (const [ key, label ] of Object.entries(actions)) {
      const choice = action(label, () => {
        editing = { id: item.id, revision: item.revision, action: key, outcome: "", blocker: "" };
        render();
        document.querySelector("[aria-label='Outcome']")?.focus();
      });
      choice.dataset.key = item.id + ":" + key;
      buttons.append(choice);
    }
    if (editing?.id === item.id && editing.revision === item.revision) panel.append(decision(item));
  }

  async function open(item, reply = false) {
    const selection = state.selectionVersion;
    const result = await callTool("card_show", withAccount({ card_id: item.card_id }), {
      current: () => state.view === "review" && selection === state.selectionVersion
    });
    if (result?.card?.id !== item.card_id || result.card.board.id !== state.board?.id) return;
    state.returnReview = true;
    await applyToolResult({ structuredContent: result });
    if (reply && state.selectedCard?.id === item.card_id) controls.reply(result.card);
  }

  function decision(item) {
    const handoff = item.handoff || state.columns.find(column => column.id === queue?.columns.in_progress)?.name;
    const labels = { review: "Record review and leave open", hand_back: "Move to " + handoff, complete: "Complete this card" };
    const form = el("div", "fz-queue__form", el("strong", null, state.actor.name + " · " + state.board.name + " #" + item.number),
      el("span", "fz-muted", "Private receipt. Your notes won’t be posted as a comment or sent to chat."));
    for (const [ key, label ] of [ [ "outcome", "Outcome" ], [ "blocker", "Remaining blocker" ] ]) {
      const field = el("textarea", "fz-draft__text");
      field.setAttribute("aria-label", label);
      field.dataset.key = item.id + ":" + key;
      field.required = key === "outcome";
      field.value = editing[key];
      field.maxLength = 500;
      field.disabled = state.busy;
      field.addEventListener("input", () => { editing[key] = field.value; });
      form.append(el("label", null, label, field));
    }
    form.append(el("div", "fz-row", action(labels[editing.action], () => record(item), true),
      action("Cancel", () => {
        const key = item.id + ":" + editing.action;
        editing = null;
        render();
        document.querySelector(`[data-key="${key}"]`)?.focus();
      })));
    return form;
  }

  async function record(item) {
    if (!editing.outcome.trim()) return notify("error", "Enter the outcome before recording it.");
    const card = state.selectedCard;
    const selection = state.selectionVersion;
    const version = generation;
    const current = () => version === generation && selection === state.selectionVersion &&
      (card ? pending(state.selectedCard) === item : state.view === "review");
    if (!current() || editing.id !== item.id || editing.revision !== item.revision) return;
    let failure;
    const result = await request("review_record", {
      item_id: item.id, expected_revision: item.revision, action: editing.action,
      outcome: editing.outcome.trim(), blocker: editing.blocker.trim() }, { current, onError: error => { failure = error; } });
    if (!current()) return;
    if (!result?.receipt && ![ -32009, -32003, -32602 ].includes(failure?.code)) return;
    editing = null;
    if (card) {
      pendingItems.delete(card);
      if (result?.receipt) cardReceipt = { selection, cardId: card.id, receipt: result.receipt };
      if (failure?.code === -32009) notify("error", "This card changed. Check the latest activity before deciding again.");
      else render();
      await refresh(true);
    } else {
      receipt = result?.receipt;
      await refresh(true);
      if (current()) await load();
    }
  }

  function receiptView(entry) {
    const label = el("strong", null, entry.actor.name + " · " + actions[entry.action]);
    const time = el("time", "fz-muted", new Date(entry.recorded_at).toLocaleString());
    const evidence = el("a", null, "Open evidence");
    try {
      const url = new URL(entry.evidence_url);
      if ([ "https:", "http:" ].includes(url.protocol) && !url.username && !url.password) {
        evidence.href = url.href;
        evidence.target = "_blank";
        evidence.rel = "noopener noreferrer";
      }
    } catch {}
    return el("section", "fz-receipt", el("div", "fz-row", label, time, evidence),
      el("p", null, entry.outcome), el("p", null, "Remaining blocker · ", entry.blocker || "None"));
  }

  return { reset, trigger, panel, load, remember, pending, forCard, resume: () => load(queue || {}) };
}
