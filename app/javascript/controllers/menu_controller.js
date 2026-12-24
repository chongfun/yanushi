import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  connect() {
    this.boundHandleClickOutside = this.handleClickOutside.bind(this)
    this.boundHandleKeydown = this.handleKeydown.bind(this)
    this.boundKeepOnScreen = this.keepOnScreen.bind(this)
    document.addEventListener("click", this.boundHandleClickOutside)
    document.addEventListener("keydown", this.boundHandleKeydown)
    this.element.addEventListener("toggle", this.boundKeepOnScreen)
  }

  disconnect() {
    document.removeEventListener("click", this.boundHandleClickOutside)
    document.removeEventListener("keydown", this.boundHandleKeydown)
    this.element.removeEventListener("toggle", this.boundKeepOnScreen)
  }

  // The panel hangs from the right edge of its button. That runs it off the
  // left of a phone screen when the button sits at the left, so the panel
  // hangs from the left edge there.
  keepOnScreen() {
    const panel = this.element.querySelector(".yn-menu")
    if (!panel) return

    panel.removeAttribute("data-align")
    if (this.element.open && panel.getBoundingClientRect().left < 0) {
      panel.setAttribute("data-align", "start")
    }
  }

  handleClickOutside(event) {
    if (this.element.open && !this.element.contains(event.target)) {
      this.element.removeAttribute("open")
    }
  }

  handleKeydown(event) {
    if (event.key === "Escape" && this.element.open) {
      this.element.removeAttribute("open")
      const summary = this.element.querySelector("summary")
      if (summary) summary.focus()
    }
  }
}
