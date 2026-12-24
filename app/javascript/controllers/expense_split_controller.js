import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [
    "toggle",
    "splitModeInput",
    "singleFields",
    "splitPanel",
    "linesContainer",
    "template",
    "totalAmount",
    "allocatedDisplay",
    "remainingDisplay",
    "singleProperty",
    "singleUnit",
    "singleKind"
  ]

  static values = {
    enabled: Boolean,
    properties: Array
  }

  connect() {
    this.nextRowIndex = this.computeInitialRowIndex()
    this.syncVisibility()
    this.recalculate()
  }

  toggleSplit(event) {
    this.enabledValue = event.target.checked
    this.syncVisibility()

    if (this.enabledValue && this.visibleRows().length === 0) {
      const row = this.appendRow()
      const propId = this.defaultPropertyId()
      const unitId = this.hasSingleUnitTarget ? this.singleUnitTarget.value : ""
      if (propId) {
        const propSelect = row.querySelector("[data-split-role='property']")
        if (propSelect) propSelect.value = propId
        this.syncUnitOptions(row, propId, unitId)
      }
      if (this.hasSingleKindTarget && this.singleKindTarget.value) {
        const kindSelect = row.querySelector("[data-split-role='lineKind']")
        if (kindSelect) kindSelect.value = this.singleKindTarget.value
      }
      if (this.hasTotalAmountTarget && this.totalAmountTarget.value) {
        const amtInput = row.querySelector("[data-split-role='amount']")
        if (amtInput) amtInput.value = this.totalAmountTarget.value
      }
    }
    this.recalculate()
  }

  addLine(event) {
    event.preventDefault()
    this.appendRow()
    this.recalculate()
  }

  removeLine(event) {
    event.preventDefault()
    const wrapper = event.target.closest("[data-split-line-row]")
    if (!wrapper) return

    const destroyInput = wrapper.querySelector("input[name*='_destroy']")
    if (destroyInput) {
      destroyInput.value = "1"
      wrapper.style.display = "none"
    } else {
      wrapper.remove()
    }
    this.recalculate()
  }

  applyPitiTemplate(event) {
    event.preventDefault()
    this.enabledValue = true
    if (this.hasToggleTarget) this.toggleTarget.checked = true
    this.syncVisibility()
    this.clearRows()

    const defaultPropId = this.defaultPropertyId()
    const kinds = [
      { lineKind: "mortgage_principal", memo: "Loan principal" },
      { lineKind: "mortgage_interest", memo: "Mortgage interest" },
      { lineKind: "escrow_funding", memo: "Tax & insurance escrow" }
    ]

    kinds.forEach(({ lineKind, memo }) => {
      const row = this.appendRow()
      if (defaultPropId) {
        const propSelect = row.querySelector("[data-split-role='property']")
        if (propSelect) propSelect.value = defaultPropId
        this.syncUnitOptions(row, defaultPropId)
      }
      const kindSelect = row.querySelector("[data-split-role='lineKind']")
      if (kindSelect) kindSelect.value = lineKind
      const memoInput = row.querySelector("[data-split-role='memo']")
      if (memoInput) memoInput.value = memo
    })

    this.recalculate()
  }

  splitEqually(event) {
    event.preventDefault()
    const props = this.propertiesValue || []
    if (props.length === 0) return

    this.enabledValue = true
    if (this.hasToggleTarget) this.toggleTarget.checked = true
    this.syncVisibility()
    this.clearRows()

    const totalCents = this.parseCents(this.hasTotalAmountTarget ? this.totalAmountTarget.value : "")
    const count = props.length
    const baseCents = totalCents > 0 ? Math.floor(totalCents / count) : 0
    const remainderCents = totalCents > 0 ? totalCents % count : 0
    const selectedKind = (this.hasSingleKindTarget && this.singleKindTarget.value) ? this.singleKindTarget.value : "insurance"

    props.forEach((prop, index) => {
      const row = this.appendRow()
      const propSelect = row.querySelector("[data-split-role='property']")
      if (propSelect) propSelect.value = String(prop.id)
      this.syncUnitOptions(row, String(prop.id))

      const kindSelect = row.querySelector("[data-split-role='lineKind']")
      if (kindSelect) kindSelect.value = selectedKind

      if (totalCents > 0) {
        const cents = baseCents + (index === 0 ? remainderCents : 0)
        const amtInput = row.querySelector("[data-split-role='amount']")
        if (amtInput) amtInput.value = (cents / 100).toFixed(2)
      }
    })

    this.recalculate()
  }

  recalculate() {
    if (!this.enabledValue) return

    const totalCents = this.parseCents(this.hasTotalAmountTarget ? this.totalAmountTarget.value : "")
    const allocatedCents = this.visibleRows().reduce((sum, row) => {
      const input = row.querySelector("[data-split-role='amount']")
      return sum + (input ? this.parseCents(input.value) : 0)
    }, 0)

    const remainingCents = totalCents - allocatedCents
    if (this.hasAllocatedDisplayTarget) {
      this.allocatedDisplayTarget.textContent = this.formatCents(allocatedCents)
    }
    if (this.hasRemainingDisplayTarget) {
      this.remainingDisplayTarget.textContent = this.formatCents(remainingCents)
      this.remainingDisplayTarget.classList.toggle("text-red-700", remainingCents !== 0)
      this.remainingDisplayTarget.classList.toggle("text-emerald-700", remainingCents === 0 && totalCents > 0)
    }
  }

  syncVisibility() {
    const active = this.enabledValue
    if (this.hasSplitModeInputTarget) {
      this.splitModeInputTarget.value = active ? "1" : "0"
    }
    if (this.hasSingleFieldsTarget) {
      this.singleFieldsTarget.classList.toggle("hidden", active)
      this.singleFieldsTarget.querySelectorAll("input, select, textarea").forEach((el) => {
        el.disabled = active
      })
    }
    if (this.hasSplitPanelTarget) {
      this.splitPanelTarget.classList.toggle("hidden", !active)
      this.splitPanelTarget.querySelectorAll("input, select, textarea").forEach((el) => {
        el.disabled = !active
      })
    }
  }

  appendRow() {
    if (typeof this.nextRowIndex !== "number") {
      this.nextRowIndex = this.computeInitialRowIndex()
    }
    const index = String(this.nextRowIndex++)
    const html = this.templateTarget.innerHTML.replace(/NEW_RECORD/g, index)
    this.linesContainerTarget.insertAdjacentHTML("beforeend", html)
    const row = this.linesContainerTarget.lastElementChild
    row.querySelectorAll("input, select, textarea").forEach((el) => {
      el.disabled = !this.enabledValue
    })
    return row
  }

  computeInitialRowIndex() {
    if (!this.hasLinesContainerTarget) return 0

    let maxIndex = -1
    this.linesContainerTarget.querySelectorAll("[name*='expense_lines_attributes']").forEach((el) => {
      const match = el.name.match(/expense_lines_attributes\]\[(\d+)\]/)
      if (match) {
        const idx = parseInt(match[1], 10)
        if (idx > maxIndex) maxIndex = idx
      }
    })
    return maxIndex + 1
  }

  clearRows() {
    this.linesContainerTarget.querySelectorAll("[data-split-line-row]").forEach((row) => {
      const destroyInput = row.querySelector("input[name*='_destroy']")
      if (destroyInput) {
        destroyInput.value = "1"
        row.style.display = "none"
      } else {
        row.remove()
      }
    })
  }

  visibleRows() {
    if (!this.hasLinesContainerTarget) return []
    return Array.from(this.linesContainerTarget.querySelectorAll("[data-split-line-row]")).filter(
      (row) => row.style.display !== "none"
    )
  }

  propertyChanged(event) {
    const row = event.target.closest("[data-split-line-row]")
    if (!row) return

    this.syncUnitOptions(row, event.target.value)
  }

  syncUnitOptions(row, propertyId, selectedUnitId = "") {
    const unitSelect = row.querySelector("[data-split-role='unit']")
    if (!unitSelect) return

    const props = this.propertiesValue || []
    const prop = props.find((p) => String(p.id) === String(propertyId))
    const units = prop && Array.isArray(prop.units) ? prop.units : []

    unitSelect.innerHTML = ""
    const blankOpt = document.createElement("option")
    blankOpt.value = ""
    blankOpt.textContent = "Whole property"
    unitSelect.appendChild(blankOpt)

    units.forEach((unit) => {
      const opt = document.createElement("option")
      opt.value = String(unit.id)
      opt.textContent = unit.name
      if (selectedUnitId && String(unit.id) === String(selectedUnitId)) {
        opt.selected = true
      }
      unitSelect.appendChild(opt)
    })
  }

  defaultPropertyId() {
    if (this.hasSinglePropertyTarget && this.singlePropertyTarget.value) {
      return this.singlePropertyTarget.value
    }
    const props = this.propertiesValue || []
    return props.length > 0 ? String(props[0].id) : ""
  }

  parseCents(raw) {
    const cleaned = String(raw || "").trim()
    if (!/^\d+(\.\d{1,2})?$/.test(cleaned)) return 0
    return Math.round(parseFloat(cleaned) * 100)
  }

  formatCents(cents) {
    const sign = cents < 0 ? "-" : ""
    const amount = (Math.abs(cents) / 100).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })
    return `${sign}$${amount}`
  }
}
