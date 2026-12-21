import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["source", "button"]

  async copy() {
    const value = this.sourceTarget.value || this.sourceTarget.textContent.trim()
    if (!value) return

    try {
      await navigator.clipboard.writeText(value)
      this.showCopied()
    } catch {
      this.sourceTarget.select?.()
      document.execCommand?.("copy")
      this.showCopied()
    }
  }

  showCopied() {
    if (!this.hasButtonTarget) return
    const original = this.buttonTarget.textContent
    this.buttonTarget.textContent = "Copied"
    setTimeout(() => {
      this.buttonTarget.textContent = original
    }, 2000)
  }
}
