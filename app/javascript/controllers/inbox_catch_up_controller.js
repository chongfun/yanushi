import { Controller } from "@hotwired/stimulus"

// Wraps the Inbox stream source. Each time the live subscription is confirmed,
// it asks the server whether the page's revision is behind. An update sent
// before that moment reached nobody, so the answer is the only way to learn
// of it. The server replies with a stream that reloads the page, or nothing.
export default class extends Controller {
  static values = { url: String }

  connect() {
    this.source = this.element.querySelector("turbo-cable-stream-source")
    if (!this.source) return

    this.observer = new MutationObserver(() => this.check())
    this.observer.observe(this.source, { attributes: true, attributeFilter: ["connected"] })
    this.check()
  }

  disconnect() {
    if (this.observer) this.observer.disconnect()
  }

  async check() {
    if (!this.source.hasAttribute("connected")) return

    const revision = document.getElementById("inbox_sync")?.dataset.inboxSyncRevisionValue
    if (revision === undefined) return

    const url = new URL(this.urlValue, window.location.origin)
    url.searchParams.set("revision", revision)

    // A failed request needs no handling here, because the next confirmed
    // subscription asks again.
    try {
      const response = await fetch(url, { headers: { Accept: "text/vnd.turbo-stream.html" } })
      if (response.status === 200) Turbo.renderStreamMessage(await response.text())
    } catch (_error) {}
  }
}
