import { Controller } from "@hotwired/stimulus"

// Ticket #6: every captured instance in the Captured pane is dim at rest (.captured-mark,
// styled in show.html.erb). Clicking an output column header selects every instance of that
// column; clicking a single cell narrows to just that row's instance(s) and scrolls the
// Captured pane so it's visible. Clicking the same selection again clears it back to all-dim.
// Running the mapping (submitting the form, whether via the Run button or auto-submit) switches
// straight to the Captured tab, so fresh highlights are visible without an extra click.
export default class extends Controller {
  static targets = ["mark", "capturedTabButton"]

  showCaptured() {
    if (this.hasCapturedTabButtonTarget && this.capturedTabButtonTarget.getAttribute("aria-selected") !== "true") {
      this.capturedTabButtonTarget.click()
    }
  }

  selectColumn({ params: { column } }) {
    this.select(column, null, false)
  }

  selectCell({ params: { column, row } }) {
    this.select(column, row, true)
  }

  select(column, row, reveal) {
    const isSameSelection = String(this.selectedColumn) === String(column) && String(this.selectedRow) === String(row)
    this.selectedColumn = isSameSelection ? null : column
    this.selectedRow = isSameSelection ? null : row

    let firstMatch = null
    this.markTargets.forEach((mark) => {
      const tags = JSON.parse(mark.dataset.tags)
      const matches = this.selectedColumn !== null && tags.some((tag) =>
        String(tag.column) === String(this.selectedColumn) &&
        (this.selectedRow === null || String(tag.row) === String(this.selectedRow))
      )
      mark.classList.toggle("captured-mark--full", matches)
      if (matches && !firstMatch) firstMatch = mark
    })

    if (reveal && firstMatch) this.reveal(firstMatch)
  }

  reveal(mark) {
    this.showCaptured()
    mark.scrollIntoView({ block: "center" })
  }
}
