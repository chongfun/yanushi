import { Controller } from "@hotwired/stimulus"

const ACTIVE_CLASSES = ["border-indigo-500", "bg-indigo-50/40"]
const IDLE_CLASSES = ["border-(--yn-border-strong)", "bg-stone-50/50"]

function formatBytes(bytes) {
  if (!Number.isFinite(bytes) || bytes < 0) return ""
  if (bytes < 1024) return `${bytes} B`
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`
}

export default class extends Controller {
  static targets = ["input", "dropzone", "filename", "submit"]

  connect() {
    this._dragDepth = 0
    this.updateFilename()
  }

  dragenter(event) {
    event.preventDefault()
    this._dragDepth += 1
    this.setDragging(true)
  }

  dragover(event) {
    event.preventDefault()
    this.setDragging(true)
  }

  dragleave(event) {
    event.preventDefault()
    this._dragDepth = Math.max(this._dragDepth - 1, 0)
    if (this._dragDepth === 0) this.setDragging(false)
  }

  drop(event) {
    event.preventDefault()
    this._dragDepth = 0
    this.setDragging(false)

    const files = event.dataTransfer?.files
    if (!files || files.length === 0 || !this.hasInputTarget) return

    const transfer = new DataTransfer()
    transfer.items.add(files[0])
    this.inputTarget.files = transfer.files
    this.updateFilename()
  }

  fileChanged() {
    this.updateFilename()
  }

  updateFilename() {
    if (!this.hasFilenameTarget || !this.hasInputTarget) return

    const file = this.inputTarget.files?.[0]
    if (file) {
      this.filenameTarget.textContent = `Selected: ${file.name} (${formatBytes(file.size)})`
      this.filenameTarget.classList.remove("hidden")
    } else {
      this.filenameTarget.textContent = ""
      this.filenameTarget.classList.add("hidden")
    }
  }

  submitting() {
    if (!this.hasSubmitTarget || this.submitTarget.disabled) return

    this._idleLabel = this.submitLabel
    this.submitTarget.disabled = true
    this.submitTarget.setAttribute("aria-busy", "true")
    this.submitLabel = "Uploading…"
  }

  // The browser's Back button can restore this page exactly as it was left,
  // with the button still disabled and no connect() call to reset it.
  pageRestored(event) {
    if (!event.persisted || !this.hasSubmitTarget || !this._idleLabel) return

    this.submitTarget.disabled = false
    this.submitTarget.removeAttribute("aria-busy")
    this.submitLabel = this._idleLabel
  }

  get submitLabel() {
    return this.submitTarget.tagName === "INPUT" ? this.submitTarget.value : this.submitTarget.textContent
  }

  set submitLabel(label) {
    if (this.submitTarget.tagName === "INPUT") {
      this.submitTarget.value = label
    } else {
      this.submitTarget.textContent = label
    }
  }

  setDragging(active) {
    if (!this.hasDropzoneTarget) return

    ACTIVE_CLASSES.forEach((cls) => this.dropzoneTarget.classList.toggle(cls, active))
    IDLE_CLASSES.forEach((cls) => this.dropzoneTarget.classList.toggle(cls, !active))
  }
}
