import { Controller } from '@hotwired/stimulus'

// Ticket #6: every captured instance in the Captured pane is dim at rest (.captured-mark,
// styled in show.html.erb). Clicking an output column header selects every instance of that
// column; clicking a single cell narrows to just that row's instance(s) and scrolls the
// Captured pane so it's visible. Clicking the same selection again clears it back to all-dim.
// Running the mapping (submitting the form, whether via the Run button or auto-submit) switches
// straight to the Captured tab, so fresh highlights are visible without an extra click -- but
// only for non-tabular and XML mappings, the only kinds the Captured pane has anything to show for,
// and not while the source textarea has focus (an auto-submit mid-typing would yank it away).
// Every path that can change the mapping type (Run, auto-submit from either the Form or YAML
// pane) fires this same form "submit" event, so syncing the disabled state here -- rather than
// on the mapping-type select's own "change" -- covers YAML edits too, where that select gets
// silently resynced server-side with no "change" event of its own. connect() covers the one
// case with no submit yet: the initial page load.
const HIGHLIGHTED_TYPES = ['non_tabular', 'xml']

export default class extends Controller {
  static targets = ['mark', 'capturedTabButton', 'sourceTabButton', 'mappingType', 'outputKlassField']

  connect () {
    this.syncCapturedTabDisabled()
  }

  showCaptured () {
    this.syncCapturedTabDisabled()
    // Still typing in the source: switching away to the read-only Captured tab would yank it from under them.
    if (document.activeElement?.closest('#source_panel')) return
    if (this.hasMappingTypeTarget && !HIGHLIGHTED_TYPES.includes(this.mappingTypeTarget.value)) return
    if (this.hasCapturedTabButtonTarget && this.capturedTabButtonTarget.getAttribute('aria-selected') !== 'true') {
      this.capturedTabButtonTarget.click()
    }
  }

  syncCapturedTabDisabled () {
    if (!this.hasCapturedTabButtonTarget || !this.hasMappingTypeTarget) return

    const disabled = !HIGHLIGHTED_TYPES.includes(this.mappingTypeTarget.value)
    this.capturedTabButtonTarget.disabled = disabled
    this.capturedTabButtonTarget.setAttribute('aria-disabled', String(disabled))

    if (disabled && this.hasSourceTabButtonTarget && this.capturedTabButtonTarget.getAttribute('aria-selected') === 'true') {
      this.sourceTabButtonTarget.click()
    }
  }

  // Picking a klass tab in the output pane: remembered in the form so a re-run renders that tab again.
  rememberOutputTab ({ params: { klass } }) {
    if (this.hasOutputKlassFieldTarget) this.outputKlassFieldTarget.value = klass
  }

  selectColumn ({ params: { column, klass } }) {
    this.select(column, null, klass, false)
  }

  selectCell ({ params: { column, row, klass } }) {
    this.select(column, row, klass, true)
  }

  // A multi-klass mapping can have the same column name in more than one klass's table: a mark
  // only matches a klass it belongs to (tags without klasses belong to every klass). A cell picks
  // its row's own instance ("T#2"); a column header picks the tab's klass ("T"), so every instance.
  select (column, row, klass, reveal) {
    const isSameSelection = String(this.selectedColumn) === String(column) && String(this.selectedRow) === String(row) &&
      String(this.selectedKlass) === String(klass)
    this.selectedColumn = isSameSelection ? null : column
    this.selectedRow = isSameSelection ? null : row
    this.selectedKlass = isSameSelection ? null : klass

    const selectedKlass = String(this.selectedKlass)
    let firstMatch = null
    this.markTargets.forEach((mark) => {
      const tags = JSON.parse(mark.dataset.tags)
      const matches = this.selectedColumn !== null && tags.some((tag) =>
        String(tag.column) === String(this.selectedColumn) &&
        (this.selectedRow === null || String(tag.row) === String(this.selectedRow)) &&
        (!tag.klasses || !this.selectedKlass ||
          tag.klasses.some((k) => k === selectedKlass || k.split('#')[0] === selectedKlass))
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
