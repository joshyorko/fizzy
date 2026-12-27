// The Rails board and the sandboxed ChatGPT board share this secret. Remember the
// board across redraws in this document only. No preferences or card data change.
customElements.define("fizzy-factory", class extends HTMLElement {
  static observedAttributes = [ "data-board", "data-count" ]
  static #board
  #events
  #gesture
  #timer
  #held = false

  attributeChangedCallback(name) {
    if (this.#events) {
      if (name === "data-board") this.#cancel()
      this.#render()
    }
  }

  connectedCallback() {
    const heading = this.parentElement
    this.#events = new AbortController()
    const { signal } = this.#events

    heading.addEventListener("pointerdown", event => this.#start(event), { signal })
    heading.addEventListener("click", event => this.#consumeHold(event), { signal, capture: true })
    document.addEventListener("keydown", event => this.#shortcut(event), { signal })
    this.#render()
  }

  disconnectedCallback() {
    this.#cancel()
    this.#events.abort()
    this.#events = null
  }

  #start(event) {
    if (!event.isPrimary || event.button !== 0 || this.contains(event.target)) return

    this.#held = false
    this.#cancel()
    this.#gesture = new AbortController()
    const { signal } = this.#gesture
    const cancel = () => this.#cancel()
    const { pointerId, clientX, clientY } = event
    this.#timer = setTimeout(() => {
      this.#held = true
      this.#toggle()
      this.#cancel()
    }, 1100)

    window.addEventListener("blur", cancel, { signal })
    document.addEventListener("pointerup", cancel, { signal, capture: true })
    document.addEventListener("pointercancel", cancel, { signal, capture: true })
    document.addEventListener("pointermove", move => {
      if (move.pointerId === pointerId && Math.hypot(move.clientX - clientX, move.clientY - clientY) > 10) cancel()
    }, { signal, capture: true })
  }

  #cancel() {
    clearTimeout(this.#timer)
    this.#gesture?.abort()
    this.#gesture = null
  }

  // A short click still opens the usual board switcher.
  #consumeHold(event) {
    if (this.#held && event.detail && !this.contains(event.target)) {
      event.preventDefault()
      event.stopImmediatePropagation()
    }
    this.#held = false
  }

  #shortcut(event) {
    if (event.code !== "KeyW" || !event.altKey || !event.shiftKey || event.metaKey || event.ctrlKey) return
    if (event.repeat || event.defaultPrevented || event.isComposing || this.closest("[inert]")) return
    if (event.target.isContentEditable || event.target.closest?.("input, textarea, select, lexxy-editor, [role=textbox]")) return
    if (document.querySelector("dialog[open], [aria-modal=true]")) return

    event.preventDefault()
    this.#toggle()
  }

  #toggle() {
    this.constructor.#board = this.hasAttribute("active") ? null : this.dataset.board
    this.#render()
    if (this.hasAttribute("active") && !matchMedia("(prefers-reduced-motion: reduce)").matches) {
      this.#unwrap()
    }
  }

  // Unwrap once on entry, never when the board redraws or a card changes.
  #unwrap() {
    const pass = document.createElement("span")
    pass.className = "factory-pass"
    pass.setAttribute("aria-hidden", "true")
    const label = document.createElement("span")
    label.dataset.name = this.parentElement.querySelector(".fz-switcher > span, .overflow-ellipsis")?.textContent || "Fizzy"
    label.textContent = "Golden Ticket"
    const colors = [ "#69dfba", "#ff7778", "#e499ff", "#ffb747" ]
    for (let index = 0; index < 32; index++) {
      const candy = document.createElement("i")
      candy.style.setProperty("--angle", `${index * 137.5}deg`)
      candy.style.setProperty("--distance", `-${38 + index % 7 * 5}em`)
      candy.style.setProperty("--sweet", colors[index % colors.length])
      pass.append(candy)
    }
    pass.append(label)
    pass.addEventListener("animationend", event => {
      if (event.animationName === "factory-reveal") pass.remove()
    })
    this.append(pass)
  }

  #render() {
    const active = Boolean(this.dataset.board) && this.constructor.#board === this.dataset.board
    this.toggleAttribute("active", active)
    if (!active && !this.hasAttribute("data-count")) return this.replaceChildren()

    // Inline chat already shows a card count. Give it a tap target without adding a toolbar item.
    let button = this.querySelector("button")
    if (!button) {
      button = document.createElement("button")
      button.type = "button"
      button.dataset.key = "factory"
      button.addEventListener("click", () => this.#toggle())
      this.append(button)
    }
    button.title = active ? "Exit candy factory" : "Enter candy factory"
    const unit = this.dataset.count === "1" ? "card" : "cards"
    button.setAttribute("aria-label", active ? button.title : `${this.dataset.count} ${unit}, enter candy factory`)
    button.textContent = active ? "×" : this.dataset.count
    if (!active) this.querySelector(".factory-pass")?.remove()
  }
})
