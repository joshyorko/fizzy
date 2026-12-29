"use strict";

function createFizzyCardControls({ state, render, integration, richText, withAccount, callTool, writeCard, createOnce, replaceCard, handleUpload, handleLoadComments, notify }) {
  const drafts = new Map();

  function forCard(card, review) {
    if (!card.board || !state.actor || card.fingerprint) return null;
    if (drafts.get(card.id)?.boardId !== card.board.id) drafts.set(card.id, { boardId: card.board.id });
    const draft = drafts.get(card.id);
    const bar = el("div", "fz-row");
    const panel = el("section", "fz-controls", review, bar);
    const target = state.actor.name + " · " + card.board.name + " #" + card.number;
    panel.setAttribute("aria-label", "Card actions for " + target);
    bar.append(el("strong", "fz-controls__target", target));
    const modes = [ [ "reply", "Reply" ], [ "assign", "Assign" ], [ "step", "Add step" ] ];
    for (const [ mode, label ] of modes) {
      const toggle = button(label, { disabled: state.busy, onClick: () => {
        draft.mode = draft.mode === mode ? null : mode;
        if (draft.mode === "assign") loadPeople(card, draft);
        else {
          render();
          if (draft.mode === "reply") draft.reply.editor.field.focus();
          if (draft.mode === "step") draft.step.focus();
        }
      } });
      toggle.dataset.key = "action:" + mode;
      toggle.setAttribute("aria-expanded", String(draft.mode === mode));
      bar.append(toggle);
    }
    if (draft.mode === "reply") panel.append(replyForm(card, draft));
    if (draft.mode === "assign") panel.append(assignees(card, draft));
    if (draft.mode === "step") panel.append(stepForm(card, draft));
    return panel;
  }

  function replyForm(card, draft) {
    if (!draft.reply) {
      const reply = draft.reply = {};
      reply.active = () => drafts.get(card.id)?.reply === reply && state.selectedCard?.id === card.id &&
        state.selectedCard?.board?.id === draft.boardId && draft.mode === "reply" && state.canWrite;
      reply.editor = richText.createEditor({
        label: "Reply to #" + card.number, placeholder: "Write a reply…",
        onFiles: files => handleUpload(card, files, reply),
        onCancel: () => { draft.mode = null; render(); }
      });
      reply.toolbar = reply.editor.toolbar();
    }
    const reply = draft.reply;
    const file = el("input", "fizzy-file-input");
    file.type = "file";
    file.multiple = true;
    file.disabled = state.busy;
    file.setAttribute("aria-label", "Attach files to reply");
    file.addEventListener("change", () => handleUpload(card, file.files, reply));
    const attach = button("Attach file", { icon: "attachment", disabled: state.busy, onClick: () => file.click() });
    const tools = el("div", "fz-editor-tools", reply.toolbar, attach, file, ...integration.library(card, reply));
    const post = button(reply.posting ? "Posting…" : "Post reply", { className: "btn--link", disabled: state.busy, onClick: async () => {
      if (!reply.active() || state.busy || reply.posting) return;
      if (reply.editor.isEmpty()) return notify("error", "Write a reply or attach a file first.");
      const body = reply.editor.value();
      reply.posting = true;
      const result = await createOnce("comment_create", reply, withAccount({ card_id: card.id, body }));
      reply.posting = false;
      if (drafts.get(card.id) !== draft) return;
      if (!result?.comment) return render();
      if (body === reply.editor.value()) {
        draft.reply = null;
        draft.mode = null;
      }
      if (result.card) {
        replaceCard(result.card);
        integration.reconcile([ result.card ]);
      }
      if (state.selectedCard?.id === card.id) await handleLoadComments(card, null, { quiet: true });
      if (drafts.get(card.id) === draft) notify("ok", result.comment.creator.name + " replied to #" + card.number);
    } });
    return el("div", "fz-editing", tools, reply.editor.field, el("div", "fz-row", post));
  }

  async function loadPeople(card, draft, page = 1) {
    if (page === 1) draft.people = [];
    const result = await callTool("user_list", withAccount({ board_id: card.board.id, limit: 50, page }));
    if (result?.users && drafts.get(card.id) === draft && draft.mode === "assign") {
      draft.people.push(...result.users);
      draft.next = result.next_page;
      render();
    }
  }

  function assignees(card, draft) {
    const row = el("div", "fz-row");
    for (const user of draft.people || []) {
      const assigned = card.assignees.some(person => person.id === user.id);
      const control = button((assigned ? "Unassign " : "Assign ") + user.name, { disabled: state.busy, onClick: () =>
        change(card, draft, "card_assign", { assignee_id: user.id, assigned: !assigned }) });
      control.setAttribute("aria-pressed", String(assigned));
      row.append(control);
    }
    if (draft.next) row.append(button("More people", { disabled: state.busy, onClick: () => loadPeople(card, draft, draft.next) }));
    if (!row.childElementCount) row.append(el("span", "fz-muted", state.busy ? "Loading people…" : "No people available."));
    return row;
  }

  function stepForm(card, draft) {
    if (!draft.step) {
      draft.step = el("input", "fz-select");
      draft.step.setAttribute("aria-label", "New step");
      draft.step.placeholder = "New step";
    }
    draft.step.disabled = state.busy;
    return el("div", "fz-row", draft.step, button("Save step", { disabled: state.busy, className: "btn--link", onClick: () => {
      const content = draft.step.value.trim();
      if (!content) return notify("error", "Enter a step first.");
      return change(card, draft, "step_create", { content });
    } }));
  }

  async function change(card, draft, name, args) {
    if (state.busy || !state.canWrite || drafts.get(card.id) !== draft) return;
    const result = await writeCard(name, card, args);
    if (!result?.card || drafts.get(card.id) !== draft) return;
    replaceCard(result.card);
    integration.reconcile([ result.card ]);
    if (name === "step_create") draft.step.value = "";
    draft.mode = null;
    notify("ok", name === "step_create" ? "Step added to #" + card.number : "Assignment saved on #" + card.number);
  }

  function reply(card) {
    const draft = drafts.get(card.id);
    if (!draft || draft.boardId !== card.board.id || !state.canWrite) return;
    draft.mode = "reply";
    render();
    draft.reply.editor.field.focus();
  }

  return { forCard, reply, reset: () => drafts.clear(), forget: id => drafts.delete(id) };
}
