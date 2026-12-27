import { Controller } from "@hotwired/stimulus"

let activeController = null
let pendingResolver = null
let pendingTrigger = null

const TONE_CLASSES = {
  danger: "yn-btn-danger",
  primary: "yn-btn-primary",
  secondary: "yn-btn-secondary"
}

function restoreFocus(trigger) {
  if (!trigger || !document.body.contains(trigger)) return

  requestAnimationFrame(() => {
    let target = trigger
    const closedDetails = trigger.closest("details:not([open])")
    if (closedDetails) {
      const summary = closedDetails.querySelector("summary")
      if (summary) target = summary
    }
    if (target && document.body.contains(target) && typeof target.focus === "function") {
      target.focus()
    }
  })
}

function settleConfirm(dialog, value, { shouldRestoreFocus = true } = {}) {
  const resolver = pendingResolver
  const trigger = pendingTrigger
  pendingResolver = null
  pendingTrigger = null

  if (dialog && dialog.open) {
    dialog.close()
  }

  if (resolver) {
    resolver(value)
  }

  if (!value && shouldRestoreFocus) {
    restoreFocus(trigger)
  }
}

export default class extends Controller {
  static targets = ["message", "confirmButton", "cancelButton"]

  connect() {
    activeController = this
    this.element._turboConfirmController = this
    this.element.dataset.connected = "true"

    // Close on backdrop click
    this._boundClick = (e) => {
      if (e.target === this.element) {
        this.cancel(e)
      }
    }
    this.element.addEventListener("click", this._boundClick)

    // Handle Escape key
    this._boundCancel = (e) => {
      e.preventDefault()
      this.cancel(e)
    }
    this.element.addEventListener("cancel", this._boundCancel)
  }

  disconnect() {
    delete this.element.dataset.connected
    if (activeController === this) activeController = null
    if (this.element._turboConfirmController === this) this.element._turboConfirmController = null

    // Cancel pending confirmation on teardown
    settleConfirm(this.element, false, { shouldRestoreFocus: false })

    if (this._boundClick) this.element.removeEventListener("click", this._boundClick)
    if (this._boundCancel) this.element.removeEventListener("cancel", this._boundCancel)
  }

  // Open dialog and return Promise<boolean>
  show(message, element = null, submitter = null) {
    return showConfirmDialog(message, element, submitter)
  }

  confirm(event) {
    if (event) event.preventDefault()
    settleConfirm(this.element, true, { shouldRestoreFocus: false })
  }

  cancel(event) {
    if (event) event.preventDefault()
    settleConfirm(this.element, false, { shouldRestoreFocus: true })
  }
}

// Turbo.setConfirmMethod handler
// Turbo passes (message, formOrElement, submitter); prefer the submitter when
// present so per-button confirm labels/tones and focus restoration target it.
export function showConfirmDialog(message, element = null, submitter = null) {
  const dialog = document.getElementById("confirm-modal")
  if (!dialog) return Promise.resolve(window.confirm(message))

  // Cancel any previously pending confirmation without pulling focus away
  // from the new dialog about to open.
  if (pendingResolver) {
    const prev = pendingResolver
    pendingResolver = null
    pendingTrigger = null
    prev(false)
  }

  const controller = dialog._turboConfirmController
  const messageEl = (controller && controller.hasMessageTarget)
    ? controller.messageTarget
    : (dialog.querySelector("#confirm-message") || dialog.querySelector("[data-turbo-confirm-target='message']"))
  if (messageEl) messageEl.textContent = message

  const confirmBtn = (controller && controller.hasConfirmButtonTarget)
    ? controller.confirmButtonTarget
    : dialog.querySelector("[data-action*='turbo-confirm#confirm']")
  const cancelBtn = (controller && controller.hasCancelButtonTarget)
    ? controller.cancelButtonTarget
    : dialog.querySelector("[data-action*='turbo-confirm#cancel']")

  const configSource = submitter?.dataset?.confirmLabel || submitter?.dataset?.confirmTone
    ? submitter
    : element
  const confirmLabel = configSource?.dataset?.confirmLabel || "Confirm"
  const requestedTone = configSource?.dataset?.confirmTone || "danger"
  const toneClass = TONE_CLASSES[requestedTone] || TONE_CLASSES.danger

  if (confirmBtn) {
    confirmBtn.textContent = confirmLabel
    confirmBtn.classList.remove(...Object.values(TONE_CLASSES))
    confirmBtn.classList.add("yn-btn", toneClass)
  }

  // Only wire fallback inline handlers when Stimulus isn't attached.
  if (!controller) {
    if (confirmBtn) {
      confirmBtn.onclick = (e) => {
        e.preventDefault()
        settleConfirm(dialog, true, { shouldRestoreFocus: false })
      }
    }
    if (cancelBtn) {
      cancelBtn.onclick = (e) => {
        e.preventDefault()
        settleConfirm(dialog, false, { shouldRestoreFocus: true })
      }
    }
  } else {
    if (confirmBtn) confirmBtn.onclick = null
    if (cancelBtn) cancelBtn.onclick = null
  }

  const triggerCandidate = submitter instanceof HTMLElement
    ? submitter
    : (element instanceof HTMLElement && element.tagName !== "FORM" ? element : null)
  pendingTrigger = triggerCandidate || (document.activeElement instanceof HTMLElement ? document.activeElement : null)

  if (!dialog.open) dialog.showModal()

  return new Promise((resolve) => {
    pendingResolver = resolve
  })
}
