import { Controller } from '@hotwired/stimulus'

// Ticket #6: every captured instance in the Captured pane is dim at rest (.captured-mark,
// styled in show.html.erb). Clicking an output column header selects every instance of that
// column; clicking a single cell narrows to just that row's instance(s) and scrolls the
// Captured pane so it's visible. Clicking the same selection again clears it back to all-dim.
// Running the mapping (submitting the form, whether via the Run button or auto-submit) switches
// straight to the Captured tab, so fresh highlights are visible without an extra click -- but
// only for non-tabular mappings, the only kind the Captured pane has anything to show for.
// Every path that can change the mapping type (Run, auto-submit from either the Form or YAML
// pane) fires this same form "submit" event, so syncing the disabled state here -- rather than
// on the mapping-type select's own "change" -- covers YAML edits too, where that select gets
// silently resynced server-side with no "change" event of its own. connect() covers the one
// case with no submit yet: the initial page load.
export default class extends Controller {
  static targets = ['mark', 'capturedTabButton', 'sourceTabButton', 'mappingType']

  connect () {
    this.syncCapturedTabDisabled()
  }

  showCaptured () {
    this.syncCapturedTabDisabled()
    if (this.hasMappingTypeTarget && this.mappingTypeTarget.value !== 'non_tabular') return
    if (this.hasCapturedTabButtonTarget && this.capturedTabButtonTarget.getAttribute('aria-selected') !== 'true') {
      this.capturedTabButtonTarget.click()
    }
  }

  syncCapturedTabDisabled () {
    if (!this.hasCapturedTabButtonTarget || !this.hasMappingTypeTarget) return

    const disabled = this.mappingTypeTarget.value !== 'non_tabular'
    this.capturedTabButtonTarget.disabled = disabled
    this.capturedTabButtonTarget.setAttribute('aria-disabled', String(disabled))

    if (disabled && this.hasSourceTabButtonTarget && this.capturedTabButtonTarget.getAttribute('aria-selected') === 'true') {
      this.sourceTabButtonTarget.click()
    }
  }

  selectColumn ({ params: { column } }) {
    this.select(column, null, false)
  }

  selectCell ({ params: { column, row } }) {
    this.select(column, row, true)
  }

  select (column, row, reveal) {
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
      mark.classList.toggle('captured-mark--full', matches)
      if (matches && !firstMatch) firstMatch = mark
    })

    if (reveal && firstMatch) this.reveal(firstMatch)
  }

  reveal (mark) {
    this.showCaptured()
    mark.scrollIntoView({ block: 'center' })
  }
}
