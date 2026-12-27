"use strict";

function el(tag, className, ...children) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  node.append(...children.filter(child => ![ undefined, null, false, "" ].includes(child)));
  return node;
}

function icon(name) {
  const mark = el("span", "icon icon--" + name);
  mark.setAttribute("aria-hidden", "true");
  return mark;
}

// A compact button shows its icon and keeps the label for assistive technology and the tooltip.
function button(label, { icon: name, compact, plain, className = "", hotkey, disabled, onClick } = {}) {
  const node = el("button", (plain ? "btn " : "btn fz-btn ") + className, name && icon(name), !compact && el("span", null, label), hotkey && keyHint(hotkey));
  node.type = "button";
  node.disabled = Boolean(disabled);
  if (compact) {
    node.classList.add("fz-btn--icon");
    node.title = label;
    node.setAttribute("aria-label", label);
  }
  if (onClick) node.addEventListener("click", onClick);
  return node;
}

function keyHint(key) {
  const hint = el("kbd", "txt-x-small hide-on-touch", key);
  hint.setAttribute("aria-hidden", "true");
  return hint;
}

// Same colour, lettering and initials as User::Avatar and User::Named, without fetching anything.
function avatar(person) {
  const colors = document.getElementById("app").dataset.avatarColors.split(" ");
  const initials = (person.name.match(/(?<![\p{L}\p{N}_])\p{L}/gu) || []).join("").toUpperCase();
  const mark = el("span", "avatar");
  mark.innerHTML = `<svg viewBox="0 0 512 512"><rect width="512" height="512"/><text x="256" y="256" dy=".35em" text-anchor="middle"></text></svg>`;
  const [ background, text ] = mark.firstChild.children;
  background.setAttribute("fill", colors[crc32(person.id) % colors.length]);
  text.textContent = initials;
  if (initials.length >= 3) {
    text.setAttribute("textLength", "85%");
    text.setAttribute("lengthAdjust", "spacingAndGlyphs");
  }
  mark.title = person.name;
  mark.setAttribute("aria-hidden", "true");
  return mark;
}

function familiarName(name) {
  const [ first, ...rest ] = name.split(/\s+/);
  return rest.length ? first + "\u00A0" + rest.map(part => part[0] + ".").join("") : name;
}

// `code` in a title, as card_html_title does it.
function titleParts(title) {
  return title.split(/`([^`]+)`/).map((part, index) => index % 2 ? el("code", null, part) : part);
}

function crc32(text) {
  let crc = -1;
  for (const byte of new TextEncoder().encode(text)) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (crc & 1 ? 0xEDB88320 : 0);
  }
  return ~crc >>> 0;
}

function daysBetween(from, to) {
  const midnight = date => new Date(date).setHours(0, 0, 0, 0);
  return Math.round((midnight(to) - midnight(from)) / 86400000);
}

// The value carries its own element so Fizzy's styles can weigh it, as local_datetime_tag's does.
function daysAgo(timestamp) {
  const days = daysBetween(timestamp, Date.now());
  const value = text => el("span", "local-time-value", String(text));
  if (days <= 0) return el("time", null, value("today"));
  if (days === 1) return el("time", null, value("yesterday"));
  return el("time", null, value(days), " days ago");
}
