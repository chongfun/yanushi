import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [ "tenancy", "amount", "availableText" ]
  static values = {
    caps: Object,
    defaultCents: Number
  }

  tenancyChanged() {
    if (!this.hasTenancyTarget) return

    const tenancyId = this.tenancyTarget.value
    const caps = this.capsValue || {}
    const cents = tenancyId && Object.prototype.hasOwnProperty.call(caps, tenancyId)
      ? Number(caps[tenancyId])
      : Number(this.defaultCentsValue || 0)

    const formatted = this.formatCents(cents)
    if (this.hasAvailableTextTarget) {
      this.availableTextTarget.textContent = `${formatted} still available.`
    }
    if (this.hasAmountTarget) {
      const dollars = (cents / 100).toFixed(2)
      if (cents > 0) {
        this.amountTarget.max = String(cents / 100)
        this.amountTarget.value = dollars
      } else {
        this.amountTarget.removeAttribute("max")
        this.amountTarget.value = "0.00"
      }
    }
  }

  formatCents(cents) {
    const absDollars = (Math.abs(cents) / 100).toLocaleString("en-US", {
      minimumFractionDigits: 2,
      maximumFractionDigits: 2
    })
    return `${cents < 0 ? "-" : ""}$${absDollars}`
  }
}
