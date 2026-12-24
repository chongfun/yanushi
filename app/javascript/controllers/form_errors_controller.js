import { Controller } from "@hotwired/stimulus"

// Moves keyboard focus to the error summary when a failed form comes back.
export default class extends Controller {
  connect() {
    // A dialog moves focus to its first invalid field on its own.
    if (this.element.closest("dialog")) return

    requestAnimationFrame(() => this.element.focus())
  }
}
