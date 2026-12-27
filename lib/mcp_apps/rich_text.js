"use strict";

// Reads and edits Action Text. Stored markup is only ever parsed in an inert document, so scripts, signed URLs
// and storage identifiers never reach the page. Whatever the editor can't edit, it shows as a locked block and
// writes back untouched.
function createFizzyRichText({ el, icon }) {
  const ALLOWED_TAGS = new Set([
    "P", "BR", "STRONG", "B", "EM", "I", "U", "S", "DEL", "MARK", "SUB", "SUP",
    "CODE", "PRE", "UL", "OL", "LI", "BLOCKQUOTE",
    "H1", "H2", "H3", "H4", "H5", "H6", "DIV", "SPAN", "A", "HR",
    "TABLE", "THEAD", "TBODY", "TR", "TH", "TD"
  ]);
  const DROP_SUBTREE_TAGS = new Set([
    "SCRIPT", "STYLE", "IFRAME", "OBJECT", "EMBED", "SVG", "MATH",
    "FORM", "INPUT", "BUTTON", "TEXTAREA", "SELECT", "LINK", "META", "BASE", "TEMPLATE"
  ]);
  const LOCKED_TAGS = new Set([ "TABLE", "FIGURE", "IMG", "VIDEO", "AUDIO", "DETAILS" ]);
  const BLOCKS = "ul, ol, pre, blockquote, h1, h2, h3, h4, h5, h6, p";
  const ALLOWED_LINK_SCHEMES = new Set([ "http:", "https:", "mailto:" ]);
  const EDITED_TAGS = { B: "STRONG", I: "EM", STRIKE: "S" };
  const MENTION = "application/vnd.actiontext.mention";

  function safeUrl(href) {
    try {
      const url = new URL(String(href).trim());
      return ALLOWED_LINK_SCHEMES.has(url.protocol) ? url.href : null;
    } catch {
      return null;
    }
  }

  function parse(html) {
    return new DOMParser().parseFromString(html || "", "text/html").body;
  }

  function sanitizeNode(node, hooks) {
    if (node.nodeType === Node.TEXT_NODE) return document.createTextNode(node.nodeValue || "");
    if (node.nodeType !== Node.ELEMENT_NODE) return null;

    const tag = node.tagName.toUpperCase();
    const replacement = hooks.replace(node, tag);
    if (replacement !== undefined) return replacement;
    if (DROP_SUBTREE_TAGS.has(tag)) return null;

    const copy = sanitizedElement(node, tag);
    copy.append(...sanitizeChildren(node, hooks));
    if (copy.nodeType === Node.ELEMENT_NODE) hooks.copied?.(node, copy);
    return copy;
  }

  function sanitizeChildren(node, hooks) {
    return Array.from(node.childNodes).map(child => sanitizeNode(child, hooks)).filter(Boolean);
  }

  function sanitizedElement(node, tag) {
    if (!ALLOWED_TAGS.has(tag)) return document.createDocumentFragment();

    const href = tag === "A" && safeUrl(node.getAttribute("href"));
    const copy = document.createElement(tag === "A" && !href ? "span" : tag);
    if (href) Object.assign(copy, { href, target: "_blank", rel: "noopener noreferrer" });
    if (tag === "TD" || tag === "TH") {
      copy.colSpan = node.colSpan;
      copy.rowSpan = node.rowSpan;
    }
    if (tag === "MARK") highlight(node, copy);
    return copy;
  }

  // Only Fizzy's own highlight palette gets through.
  function highlight(node, copy) {
    const style = node.getAttribute("style") || "";
    const background = /var\(--highlight-bg-[1-9]\)/.exec(style);
    const color = /var\(--highlight-[1-9]\)/.exec(style);
    if (background) copy.style.backgroundColor = background[0];
    if (color) copy.style.color = color[0];
  }

  function describe(attachment) {
    const text = attachment.textContent.replace(/\s+/g, " ").trim();
    const portrait = attachment.querySelector("img[title]");
    const person = portrait && { id: /\/users\/([a-z0-9]+)\/avatar/.exec(portrait.getAttribute("src"))?.[1] || "", name: portrait.title };
    const name = attachment.getAttribute("filename") || attachment.querySelector(".attachment__name")?.textContent.trim();
    return {
      mention: attachment.getAttribute("content-type") === MENTION,
      person,
      name: name || attachment.getAttribute("caption") || text || "Attachment",
      size: attachment.querySelector(".attachment__size")?.textContent.trim() || "",
      inline: !name
    };
  }

  function fileLabel({ mention, person, inline, name, size }) {
    if (mention) return el("span", "fz-mention", person && avatar(person), name.replace(/^@/, ""));
    if (inline) return el("span", "fz-mention", name);
    return el("div", "attachment attachment--file", el("span", "attachment__icon", name.split(".").pop().slice(0, 4)),
      el("div", "attachment__caption", el("strong", "attachment__name", name), size && el("span", "attachment__size", size)));
  }

  // `figure` can turn a named attachment into its authorized preview.
  function renderRichText(container, html, fallbackText, figure) {
    const page = parse(html);
    const content = sanitizeChildren(page.querySelector(".action-text-content") || page, {
      replace(node, tag) {
        if (tag !== "ACTION-TEXT-ATTACHMENT") return undefined;
        const details = describe(node);
        return figure?.(details) || fileLabel(details);
      }
    });
    container.replaceChildren(...content);
    if (!container.textContent.trim() && !container.querySelector("img, table, hr") && fallbackText) {
      container.replaceChildren(el("p", null, fallbackText));
    }
    for (const table of container.querySelectorAll("table")) {
      const scroller = el("div", "lexxy-content__table-wrapper");
      table.replaceWith(scroller);
      scroller.append(table);
    }
  }

  // `html` is the stored source. `renderedHtml` only supplies readable names for its attachments.
  function createEditor({ html, renderedHtml, label, placeholder, preview, onInput, onFiles, onSubmit, onCancel }) {
    const originals = [];
    const removed = new Set();
    const details = new Map();
    let changed = false;
    let deletingAtCaret = false;

    const field = el("div", "fizzy-editor fizzy-richtext lexxy-content");
    field.contentEditable = "true";
    field.setAttribute("role", "textbox");
    field.setAttribute("aria-multiline", "true");
    field.setAttribute("aria-label", label);
    field.dataset.placeholder = placeholder || "";

    for (const attachment of parse(renderedHtml).querySelectorAll("action-text-attachment")) {
      details.set(attachment.getAttribute("sgid"), describe(attachment));
    }

    const remember = node => originals.push(node) - 1;

    function touch() {
      changed = true;
      field.classList.toggle("is-empty", isEmpty());
      onInput?.();
    }

    function lock(node, className, name, ...content) {
      const block = el("span", className, ...content);
      block.contentEditable = "false";
      block.dataset.kept = remember(node);
      block.dataset.locked = "";
      if (name) {
        const remove = el("button", "fz-remove", icon("close"));
        remove.type = "button";
        remove.setAttribute("aria-label", "Remove " + name);
        remove.addEventListener("click", () => {
          removed.add(block.dataset.kept);
          block.remove();
          field.focus();
          touch();
        });
        block.append(remove);
      }
      return block;
    }

    function lockAttachment(node, known) {
      const info = known || details.get(node.getAttribute("sgid")) || describe(node);
      const src = known?.src || preview?.(info.name);
      if (info.mention || info.inline) return lock(node, "fz-chip", null, fileLabel(info));

      const thumbnail = src && el("img", "fz-thumb");
      if (thumbnail) Object.assign(thumbnail, { src, alt: "" });
      return lock(node, "fz-chip fz-chip--file", info.name, thumbnail || icon("attachment"), el("span", "fz-file__name", info.name));
    }

    const hooks = {
      replace(node, tag) {
        if (tag === "ACTION-TEXT-ATTACHMENT") return lockAttachment(node);
        if (LOCKED_TAGS.has(tag)) {
          const name = tag === "TABLE" ? "table" : "media";
          const content = tag === "TABLE" ? sanitizeNode(node, { replace: () => undefined }) : name;
          return lock(node, "fz-chip fz-chip--block", name, content);
        }
        return undefined;
      },
      copied(original, copy) {
        if (original.attributes.length) copy.dataset.kept = remember(original);
      }
    };

    field.append(...sanitizeChildren(parse(html), hooks));
    if (!field.childNodes.length) field.append(el("p", null, el("br")));
    field.classList.toggle("is-empty", isEmpty());

    function isEmpty() {
      return !field.textContent.trim() && !field.querySelector("[data-locked], hr, li");
    }

    // Typing over a selection must not silently detach files. Only the remove button or a deliberate
    // backspace next to a block takes it out.
    function restoreLostBlocks() {
      originals.forEach((node, index) => {
        const key = String(index);
        if (field.querySelector(`[data-kept="${key}"]`)) return removed.delete(key);
        if (!removed.has(key) && blocks.has(key)) {
          if (deletingAtCaret) removed.add(key);
          else field.append(blocks.get(key));
        }
      });
      deletingAtCaret = false;
    }

    const blocks = new Map(Array.from(field.querySelectorAll("[data-locked]"), block => [ block.dataset.kept, block ]));

    function value() {
      const page = document.implementation.createHTMLDocument("");
      page.body.append(...writeChildren(field, page));
      while (page.body.lastElementChild?.matches("p") && !page.body.lastElementChild.textContent.trim() &&
          !page.body.lastElementChild.querySelector("action-text-attachment") && !page.body.lastChild.nodeValue?.trim()) {
        page.body.lastElementChild.remove();
      }
      return page.body.innerHTML.trim();
    }

    function writeChildren(node, page) {
      return Array.from(node.childNodes).map(child => write(child, page)).filter(Boolean);
    }

    function write(node, page) {
      if (node.nodeType === Node.TEXT_NODE) return page.createTextNode(node.nodeValue);
      if (node.nodeType !== Node.ELEMENT_NODE) return null;

      const original = originals[node.dataset.kept];
      if (original && "locked" in node.dataset) return page.importNode(original, true);

      const tag = EDITED_TAGS[node.tagName] || node.tagName;
      const kept = original?.tagName === node.tagName;
      const copy = ALLOWED_TAGS.has(tag) && (kept || tag !== "SPAN") ? page.createElement(tag) : page.createDocumentFragment();
      if (kept) for (const { name, value } of original.attributes) copy.setAttribute(name, value);
      else if (tag === "A" && safeUrl(node.href)) copy.setAttribute("href", safeUrl(node.href));
      copy.append(...writeChildren(node, page));

      // Browsers leave a new list inside the paragraph it came from. That isn't valid HTML.
      if (tag === "P" && copy.querySelector(BLOCKS)) {
        const unwrapped = page.createDocumentFragment();
        unwrapped.append(...copy.childNodes);
        return unwrapped;
      }
      return copy;
    }

    function insertEmbed(embed, info) {
      const node = parse(embed).querySelector("action-text-attachment");
      if (!node) return;
      const block = lockAttachment(node, info);
      blocks.set(block.dataset.kept, block);
      const { anchorNode } = getSelection();
      const current = Array.from(field.childNodes).find(child => child.contains(anchorNode));
      if (current) current.after(block);
      else field.append(block);
      if (!block.nextElementSibling) block.after(el("p", null, el("br")));
      touch();
    }

    function command(name, argument) {
      field.focus();
      document.execCommand("defaultParagraphSeparator", false, "p");
      document.execCommand(name, false, argument);
    }

    field.addEventListener("focus", () => document.execCommand("defaultParagraphSeparator", false, "p"));
    field.addEventListener("beforeinput", event => {
      deletingAtCaret = /^deleteContent(?:Backward|Forward)$/.test(event.inputType) && getSelection().isCollapsed;
    });
    field.addEventListener("input", () => {
      restoreLostBlocks();
      touch();
    });
    field.addEventListener("paste", event => {
      event.preventDefault();
      const { files } = event.clipboardData;
      const pasted = event.clipboardData.getData("text/plain");
      const markup = event.clipboardData.getData("text/html");
      if (files.length && onFiles) onFiles(files);
      else if (!getSelection().isCollapsed && safeUrl(pasted)) command("createLink", safeUrl(pasted));
      else if (markup) {
        const clean = el("div", null, ...sanitizeChildren(parse(markup), { replace: () => undefined }));
        command("insertHTML", clean.innerHTML);
      } else command("insertText", pasted);
    });
    field.addEventListener("drop", event => {
      event.preventDefault();
      if (event.dataTransfer.files.length && onFiles) onFiles(event.dataTransfer.files);
    });
    field.addEventListener("click", event => {
      if (event.target.closest("a")) event.preventDefault();
    });
    field.addEventListener("keydown", event => {
      if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
        event.preventDefault();
        onSubmit?.();
      } else if (event.key === "Escape" && onCancel) {
        event.stopPropagation();
        onCancel();
      }
    });

    function toolbar() {
      const bar = el("div", "fz-format");
      bar.setAttribute("role", "toolbar");
      bar.setAttribute("aria-label", "Formatting");
      const block = () => String(document.queryCommandValue("formatBlock")).toLowerCase();
      const toggleBlock = name => () => command("formatBlock", block() === name ? "p" : name);
      const toggle = (name, mark, run, active) => {
        const button = el("button", "fz-format__btn fz-format__btn--" + mark, name[0]);
        button.type = "button";
        button.title = name;
        button.setAttribute("aria-label", name);
        button.addEventListener("mousedown", event => event.preventDefault());
        button.addEventListener("click", () => { run(); refresh(); });
        button.refresh = () => button.setAttribute("aria-pressed", String(Boolean(active())));
        return button;
      };
      const inline = name => [ () => command(name), () => document.queryCommandState(name) ];
      const buttons = [
        toggle("Bold", "bold", ...inline("bold")),
        toggle("Italic", "italic", ...inline("italic")),
        toggle("Heading", "heading", toggleBlock("h2"), () => block() === "h2"),
        toggle("Bulleted list", "bullets", ...inline("insertUnorderedList")),
        toggle("Numbered list", "numbers", ...inline("insertOrderedList"))
      ];
      const refresh = () => buttons.forEach(button => button.refresh());
      for (const event of [ "keyup", "mouseup", "input", "focus" ]) field.addEventListener(event, refresh);
      bar.append(...buttons);
      return bar;
    }

    return { field, toolbar, value, insertEmbed, isEmpty, get changed() { return changed; } };
  }

  return { renderRichText, createEditor };
}
