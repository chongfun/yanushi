import { Controller } from "@hotwired/stimulus"

// Connects to data-controller="tax-profile-form"
export default class extends Controller {
  static targets = ["typeSelect", "otherContainer", "otherInput", "fairRentalInput", "personalUseInput", "mixedUseWarning"]

  connect() {
    this.toggleOther()
    this.updateMixedUseWarning()
  }

  typeChanged() {
    this.toggleOther()
  }

  daysChanged() {
    this.updateMixedUseWarning()
  }

  toggleOther() {
    if (!this.hasTypeSelectTarget || !this.hasOtherContainerTarget) return

    const isOther = this.typeSelectTarget.value === "other"
    if (isOther) {
      this.otherContainerTarget.classList.remove("hidden")
      if (this.hasOtherInputTarget) {
        this.otherInputTarget.required = true
      }
    } else {
      this.otherContainerTarget.classList.add("hidden")
      if (this.hasOtherInputTarget) {
        this.otherInputTarget.required = false
        this.otherInputTarget.value = ""
      }
    }
  }

  updateMixedUseWarning() {
    if (!this.hasMixedUseWarningTarget) return

    const rental = parseInt(this.hasFairRentalInputTarget ? this.fairRentalInputTarget.value : "", 10) || 0
    const personal = parseInt(this.hasPersonalUseInputTarget ? this.personalUseInputTarget.value : "", 10) || 0
    const warn = personal > 14 || (rental > 0 && personal > rental * 0.1)

    this.mixedUseWarningTarget.classList.toggle("hidden", !warn)
  }
}
