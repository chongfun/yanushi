import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["dialog", "content", "title"]

  connect() {
    this._triggerElement = null

    // Close when clicking outside the dialog content
    this._boundDialogClick = (e) => {
      if (e.target === this.dialogTarget) {
        this.close()
      }
    }
    this.dialogTarget.addEventListener('click', this._boundDialogClick)

    // Handle native dialog cancel event (e.g. Escape key)
    this._boundDialogCancel = (e) => {
      e.preventDefault()
      this.close()
    }
    this.dialogTarget.addEventListener('cancel', this._boundDialogCancel)

    this._boundFrameLoad = (e) => {
      const targetFrame = e.target
      const modalFrame = this.hasContentTarget ? this.contentTarget.querySelector("turbo-frame") : document.getElementById("modal-frame")
      if (targetFrame === modalFrame || (modalFrame && modalFrame.contains(targetFrame))) {
        this._closing = false
        this._clearPending()
        this._clearFetchError()
        if (modalFrame && modalFrame.innerHTML.trim() !== "") {
          const title = modalFrame.dataset.modalTitle ||
                        modalFrame.getAttribute("data-modal-title") ||
                        modalFrame.querySelector("[data-modal-title]")?.getAttribute("data-modal-title") ||
                        modalFrame.querySelector("[data-modal-title]")?.dataset.modalTitle ||
                        this._triggerElement?.getAttribute("data-modal-title")
          if (title && this.hasTitleTarget) {
            this.titleTarget.textContent = title
          }
          this.open()
        }
      }
    }
    document.addEventListener("turbo:frame-load", this._boundFrameLoad)
    document.addEventListener("turbo:frame-render", this._boundFrameLoad)

    // Listen for custom turbo stream action "close_modal" and frame updates
    this.streamListener = (event) => {
      const action = event.target.getAttribute("action")
      const target = event.target.getAttribute("target")
      if (action === "close_modal") {
        this.close()
        // Prevent Turbo from trying to find a built-in action and failing
        event.preventDefault()
      } else if (target === "modal-frame" || target === "modal-content") {
        // Turbo fires this event before it swaps the new form in, so focus
        // moves once the stream has rendered and the failed fields exist. It
        // waits one more frame, since Turbo then puts focus back on the field
        // that had it before the swap.
        const render = event.detail.render
        event.detail.render = async (streamElement) => {
          await render(streamElement)
          requestAnimationFrame(() => this._focusFirstInvalidOrAutofocus())
        }
      }
    }
    document.addEventListener("turbo:before-stream-render", this.streamListener)

    // Track the trigger for focus restoration, and mark it busy so the click
    // has visible feedback while the frame request is in flight. The
    // pending state lives on the trigger, not inside the dialog, so it cannot
    // interfere with where focus lands when the form arrives.
    this._clickListener = (event) => {
      const trigger = event.target.closest("[data-turbo-frame='modal-frame']")
      if (trigger) {
        this._triggerElement = trigger
        this._awaitingFrame = true
        trigger.setAttribute("aria-busy", "true")
      }
    }
    document.addEventListener("click", this._clickListener, true)

    // A frame request that fails leaves nothing on screen, so say so.
    this._fetchErrorListener = () => {
      if (!this._awaitingFrame) return
      this._clearPending()
      const flash = document.getElementById("flash-messages")
      if (!flash) return
      const alert = document.createElement("div")
      alert.className = "yn-alert yn-alert-danger shadow-lg pointer-events-auto flex items-center justify-between gap-3"
      alert.setAttribute("role", "alert")
      alert.dataset.controller = "toast"
      alert.dataset.toastTimeoutValue = "0"
      const message = document.createElement("span")
      message.className = "break-words font-medium"
      message.textContent = "That could not be loaded. Check your connection and try again."
      const closeBtn = document.createElement("button")
      closeBtn.type = "button"
      closeBtn.className = "yn-btn yn-btn-ghost yn-btn-sm shrink-0 -mr-1"
      closeBtn.dataset.action = "toast#close"
      closeBtn.setAttribute("aria-label", "Close notification")
      closeBtn.innerHTML = "&times;"
      alert.append(message, closeBtn)
      flash.appendChild(alert)
      this._fetchErrorToast = alert
    }
    document.addEventListener("turbo:fetch-request-error", this._fetchErrorListener)
  }

  disconnect() {
    if (this._closeTimeout) clearTimeout(this._closeTimeout)
    if (this._boundDialogClick) this.dialogTarget.removeEventListener('click', this._boundDialogClick)
    if (this._boundDialogCancel) this.dialogTarget.removeEventListener('cancel', this._boundDialogCancel)
    if (this._boundFrameLoad) {
      document.removeEventListener("turbo:frame-load", this._boundFrameLoad)
      document.removeEventListener("turbo:frame-render", this._boundFrameLoad)
    }
    if (this._trapListener) this.dialogTarget.removeEventListener("keydown", this._trapListener)
    document.removeEventListener("turbo:before-stream-render", this.streamListener)
    document.removeEventListener("click", this._clickListener, true)
    document.removeEventListener("turbo:fetch-request-error", this._fetchErrorListener)
  }

  open() {
    if (!this.dialogTarget.open) {
      this.dialogTarget.showModal()
    }

    // Focus invalid field or autofocus target
    requestAnimationFrame(() => {
      this._focusFirstInvalidOrAutofocus()
    })

    // Trap focus inside dialog
    if (!this._trapListener) {
      this._trapListener = (e) => this._handleKeydown(e)
      this.dialogTarget.addEventListener("keydown", this._trapListener)
    }
  }

  _modalFrame() {
    return this.hasContentTarget ? this.contentTarget.querySelector("turbo-frame") : document.getElementById("modal-frame")
  }

  _clearPending() {
    this._awaitingFrame = false
    document.querySelectorAll("[data-turbo-frame='modal-frame'][aria-busy]").forEach((el) => el.removeAttribute("aria-busy"))
  }

  // The connection error stays until closed, so a retry that works removes it.
  _clearFetchError() {
    this._fetchErrorToast?.remove()
    this._fetchErrorToast = null
  }

  _focusFirstInvalidOrAutofocus() {
    if (!this.dialogTarget.open) return
    // A field inside a folded section is invalid but cannot take focus, so
    // only a field on screen counts.
    const firstInvalid = Array.from(this.dialogTarget.querySelectorAll("[aria-invalid='true'], .yn-field-invalid"))
      .find((el) => el.getClientRects().length > 0)
    if (firstInvalid) {
      firstInvalid.focus()
      return
    }
    // The close button comes first in the dialog, so a form with no autofocus
    // field starts on its own first control instead.
    const autofocusEl = this.dialogTarget.querySelector("[autofocus]")
    const firstFocusable = autofocusEl || this._firstFocusable(this.contentTarget) || this._firstFocusable()
    if (firstFocusable) firstFocusable.focus()
  }

  close(event) {
    if (event) event.preventDefault()
    this._closing = true
    this._clearPending()

    if (this._trapListener) {
      this.dialogTarget.removeEventListener("keydown", this._trapListener)
      this._trapListener = null
    }

    if (this.dialogTarget.open) {
      this.dialogTarget.close()
    }

    const frame = this.contentTarget.querySelector("turbo-frame")
    if (frame) {
      frame.innerHTML = ""
      frame.src = ""
      frame.removeAttribute("src")
      frame.removeAttribute("complete")
    }
    if (this.hasTitleTarget) this.titleTarget.textContent = ""

    // Restore focus to trigger or fallback
    const trigger = this._triggerElement
    this._triggerElement = null

    requestAnimationFrame(() => {
      this._closing = false
      if (trigger && document.body.contains(trigger)) {
        trigger.focus()
      } else {
        const fallback = document.getElementById("tenancy_balance") ||
                         document.querySelector("#tenancy_actions summary") ||
                         document.getElementById("tenancy_actions") ||
                         document.querySelector("main")
        if (fallback) {
          if (!fallback.hasAttribute("tabindex") && fallback.tagName !== "BUTTON" && fallback.tagName !== "A" && fallback.tagName !== "SUMMARY") {
            fallback.setAttribute("tabindex", "-1")
          }
          fallback.focus()
        }
      }
    })
  }

  // ── Focus trap helpers ──

  _handleKeydown(event) {
    if (event.key === "Escape") {
      event.preventDefault()
      this.close()
      return
    }

    if (event.key !== "Tab") return

    const focusable = this._focusableElements()
    if (focusable.length === 0) return

    const first = focusable[0]
    const last = focusable[focusable.length - 1]

    if (event.shiftKey) {
      // Shift+Tab: wrap from first to last
      if (document.activeElement === first) {
        event.preventDefault()
        last.focus()
      }
    } else {
      // Tab: wrap from last to first
      if (document.activeElement === last) {
        event.preventDefault()
        first.focus()
      }
    }
  }

  _focusableElements(root = this.dialogTarget) {
    return Array.from(
      root.querySelectorAll(
        'a[href], button:not([disabled]), textarea:not([disabled]), input:not([disabled]):not([type="hidden"]), select:not([disabled]), [tabindex]:not([tabindex="-1"])'
      )
    ).filter((el) => el.getClientRects().length > 0)
  }

  _firstFocusable(root = this.dialogTarget) {
    const elements = this._focusableElements(root)
    return elements.length > 0 ? elements[0] : null
  }
}
