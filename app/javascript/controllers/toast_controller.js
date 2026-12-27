import { Controller } from "@hotwired/stimulus"

const MIN_RESUME_MS = 1000

export default class extends Controller {
  static values = {
    timeout: { type: Number, default: 4000 }
  }

  connect() {
    this.remaining = this.timeoutValue
    this.hovered = false
    this.focused = false
    this.manualPaused = false
    this.closed = false
    this.startedAt = null
    this.timeoutId = null
    this.replaceRepeats()
    this.startTimer()
  }

  // A toast with no timeout stays until someone closes it, so an action that
  // keeps failing the same way would stack copies. The newest one replaces the
  // older ones, and as a new element it is announced again.
  replaceRepeats() {
    if (this.timeoutValue > 0) return

    const text = this.element.textContent.replace(/\s+/g, " ").trim()
    let older = this.element.previousElementSibling
    while (older) {
      const previous = older.previousElementSibling
      if (older.dataset.toastTimeoutValue === "0" && older.textContent.replace(/\s+/g, " ").trim() === text) older.remove()
      older = previous
    }
  }

  get isPaused() {
    return this.hovered || this.focused || this.manualPaused
  }

  disconnect() {
    this.clearTimer()
  }

  startTimer() {
    this.clearTimer()
    if (this.closed || this.isPaused || this.timeoutValue <= 0 || this.remaining <= 0) return

    this.startedAt = Date.now()
    this.timeoutId = setTimeout(() => {
      this.close()
    }, this.remaining)
  }

  clearTimer() {
    if (this.timeoutId) {
      clearTimeout(this.timeoutId)
      this.timeoutId = null
    }
  }

  pause(event) {
    if (this.closed || this.timeoutValue <= 0) return

    const wasPaused = this.isPaused
    if (event?.type === "mouseenter") {
      this.hovered = true
    } else if (event?.type === "focusin") {
      this.focused = true
    } else {
      this.manualPaused = true
    }

    if (!wasPaused) {
      if (this.startedAt !== null) {
        this.remaining = Math.max(this.remaining - (Date.now() - this.startedAt), 0)
        this.startedAt = null
      }
      this.clearTimer()
    }
  }

  resume(event) {
    if (this.closed || this.timeoutValue <= 0) return

    const wasPaused = this.isPaused
    if (event?.type === "mouseleave") {
      this.hovered = false
    } else if (event?.type === "focusout") {
      if (event.relatedTarget && this.element.contains(event.relatedTarget)) return
      this.focused = false
    } else {
      this.hovered = false
      this.focused = false
      this.manualPaused = false
    }

    if (wasPaused && !this.isPaused) {
      this.remaining = Math.max(this.remaining, MIN_RESUME_MS)
      this.startTimer()
    }
  }

  close() {
    if (this.closed) return
    this.closed = true
    this.clearTimer()

    this.element.style.transition = "opacity 0.3s ease, transform 0.3s ease"
    this.element.style.opacity = "0"
    this.element.style.transform = "translateX(1rem)"
    const removeElement = () => {
      if (this.element && this.element.parentNode) {
        this.element.remove()
      }
    }
    this.element.addEventListener("transitionend", removeElement, { once: true })
    setTimeout(removeElement, 350)
  }
}
