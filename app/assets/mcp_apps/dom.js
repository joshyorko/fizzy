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
function button(label, { icon: name, compact, className = "", disabled, onClick } = {}) {
  const node = el("button", "btn fz-btn " + className, name && icon(name), !compact && el("span", null, label));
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

// Same colour and initials as User::Avatar and User::Named, without fetching anything.
function avatar(person) {
  const colors = document.getElementById("app").dataset.avatarColors.split(" ");
  const initials = (person.name.match(/(?<![\p{L}\p{N}_])\p{L}/gu) || []).join("").toUpperCase();
  const mark = el("span", "avatar fz-avatar", initials);
  mark.style.backgroundColor = colors[crc32(person.id) % colors.length];
  mark.title = person.name;
  mark.setAttribute("aria-hidden", "true");
  return mark;
}

function crc32(text) {
  let crc = -1;
  for (const byte of new TextEncoder().encode(text)) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (crc & 1 ? 0xEDB88320 : 0);
  }
  return ~crc >>> 0;
}

function daysAgo(timestamp) {
  const midnight = date => new Date(date).setHours(0, 0, 0, 0);
  const days = Math.round((midnight(Date.now()) - midnight(timestamp)) / 86400000);
  if (Number.isNaN(days)) return "";
  if (days <= 0) return "today";
  if (days === 1) return "yesterday";
  return days < 60 ? days + " days ago" : new Date(timestamp).toLocaleDateString(undefined, { month: "short", day: "numeric", year: "numeric" });
}
