"use strict";

function createFizzyReview({ state, render, callTool, withAccount, applyToolResult, controls, notify, refresh }) {
  const roles = { decision: "Needs a decision", recheck: "Recheck", waiting: "Waiting", in_progress: "In progress" };
  const actions = { review: "Review", hand_back: "Hand back", complete: "Complete" };
  let queue, editing, after, receipt, configuring;
  let generation = 0;

  function reset() {
    generation++;
    state.returnReview = false;
    queue = editing = after = receipt = configuring = null;
  }

  function request(name, args) {
    const version = generation;
    return callTool(name, withAccount({ board_id: state.board.id, ...args }), {
      current: () => version === generation && state.view === "review"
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
    else if (state.canWrite) {
      buttons.append(action("Draft reply", () => open(item, true)));
      for (const [ key, label ] of Object.entries(actions)) {
        buttons.append(action(label, () => {
          editing = { id: item.id, action: key, outcome: "", blocker: "" };
          render();
          document.querySelector("[aria-label='Outcome']")?.focus();
        }));
      }
    }
    view.append(buttons);
    if (!item.receipt && editing?.id === item.id) view.append(decision(item));
    return view;
  }

  async function open(item, reply = false) {
    const version = generation;
    const result = await callTool("card_show", withAccount({ card_id: item.card_id }));
    if (!result?.card || version !== generation || result.card.board.id !== state.board?.id) return;
    state.returnReview = true;
    await applyToolResult({ structuredContent: result });
    if (reply && state.selectedCard?.id === item.card_id) controls.reply(result.card);
  }

  function decision(item) {
    const handoff = state.columns.find(column => column.id === queue.columns.in_progress)?.name;
    const labels = { review: "Record review and leave open", hand_back: "Move to " + handoff, complete: "Complete this card" };
    const form = el("div", "fz-queue__form", el("strong", null, state.actor.name + " · " + state.board.name + " #" + item.number));
    for (const [ key, label ] of [ [ "outcome", "Outcome" ], [ "blocker", "Remaining blocker" ] ]) {
      const field = el("textarea", "fz-draft__text");
      field.setAttribute("aria-label", label);
      field.value = editing[key];
      field.maxLength = 500;
      field.disabled = state.busy;
      field.addEventListener("input", () => { editing[key] = field.value; });
      form.append(el("label", null, label, field));
    }
    form.append(el("div", "fz-row", action(labels[editing.action], () => record(item), true),
      action("Cancel", () => { editing = null; render(); })));
    return form;
  }

  async function record(item) {
    if (!editing.outcome.trim()) return notify("error", "Enter the outcome before recording it.");
    const result = await request("review_record", { item_id: item.id, expected_revision: item.revision,
      action: editing.action, outcome: editing.outcome.trim(), blocker: editing.blocker.trim() });
    if (!result?.receipt) return;
    receipt = result.receipt;
    editing = null;
    if (receipt.action !== "review") await refresh(true);
    if (state.view !== "review") return;
    await load();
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

  return { reset, trigger, panel, load };
}
