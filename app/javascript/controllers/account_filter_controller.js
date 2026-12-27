import { Controller } from "@hotwired/stimulus"

// Keeps the account ledger's property and tenancy filters compatible before
// auto-submitting, since AccountsController#show returns 404 for a mismatched pair.
export default class extends Controller {
  static targets = ["propertySelect", "tenancySelect"]

  propertyChanged() {
    if (this.hasPropertySelectTarget && this.hasTenancySelectTarget) {
      const selectedPropertyId = this.propertySelectTarget.value
      const selectedOption = this.tenancySelectTarget.selectedOptions[0]
      const tenancyPropertyId = selectedOption?.dataset?.propertyId
      if (selectedPropertyId && tenancyPropertyId && tenancyPropertyId !== selectedPropertyId) {
        this.tenancySelectTarget.value = ""
      }
    }
    this.element.requestSubmit()
  }

  tenancyChanged() {
    if (this.hasPropertySelectTarget && this.hasTenancySelectTarget) {
      const selectedOption = this.tenancySelectTarget.selectedOptions[0]
      const tenancyPropertyId = selectedOption?.dataset?.propertyId
      if (this.propertySelectTarget.value && tenancyPropertyId && tenancyPropertyId !== this.propertySelectTarget.value) {
        this.propertySelectTarget.value = tenancyPropertyId
      }
    }
    this.element.requestSubmit()
  }
}
