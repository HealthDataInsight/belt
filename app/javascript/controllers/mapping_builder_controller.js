import { Controller } from '@hotwired/stimulus'

// Adds/removes column and field-mapping rows, cloning <template> markup rendered server-side
// (so the row HTML has exactly one source of truth) and substituting fresh index placeholders.
// Field indices only need to be unique within their own column, but a single ever-incrementing
// counter is simpler than tracking that per column and is just as safe.
//
// Columns are paged one at a time: all of them stay in the DOM (so removed/hidden columns still
// submit with the form, same as any other field), only visibility is toggled.
export default class extends Controller {
  static targets = ['columnsList', 'columnTemplate', 'fieldTemplate', 'position']
  static values = { columnIndex: Number, fieldIndex: { type: Number, default: 1000 }, position: { type: Number, default: 0 } }

  connect () {
    this.render()
  }

  addColumn () {
    const index = this.columnIndexValue++
    const html = this.columnTemplateTarget.innerHTML.replaceAll('__COLUMN__', index)
    this.columnsListTarget.insertAdjacentHTML('beforeend', html)
    this.syncTypePanels(this.columnsListTarget.lastElementChild)
    this.positionValue = this.columns().length - 1
    this.render()
  }

  addField (event) {
    const columnEl = event.currentTarget.closest('[data-column-index]')
    const index = this.fieldIndexValue++
    const html = this.fieldTemplateTarget.innerHTML
      .replaceAll('__COLUMN__', columnEl.dataset.columnIndex)
      .replaceAll('__FIELD__', index)
    columnEl.querySelector('[data-fields-list]').insertAdjacentHTML('beforeend', html)
    this.syncTypePanels(columnEl.querySelector('[data-fields-list]').lastElementChild)
    columnEl.querySelector('[data-fields-card]').classList.remove('hidden')
  }

  // The templates are rendered for the mapping type the page loaded with, so a row added after
  // switching type shows the current type's options instead (as mapping-tabs#show does).
  syncTypePanels (row) {
    const type = this.element.querySelector('[name="mapping[mapping_type]"]')?.value
    row.querySelectorAll('[data-tabs-group="mapping_type"]').forEach((panel) => {
      panel.classList.toggle('hidden', panel.dataset.tab !== type)
    })
  }

  removeColumn (event) {
    event.currentTarget.closest('[data-column-index]').remove()
    this.positionValue = Math.max(0, Math.min(this.positionValue, this.columns().length - 1))
    this.render()
    this.dispatchChange()
  }

  removeField (event) {
    const columnEl = event.currentTarget.closest('[data-column-index]')
    event.currentTarget.closest('[data-field-index]').remove()
    columnEl.querySelector('[data-fields-card]').classList.toggle('hidden', columnEl.querySelector('[data-fields-list]').children.length === 0)
    this.dispatchChange()
  }

  previous () {
    this.positionValue = Math.max(0, this.positionValue - 1)
    this.render()
  }

  next () {
    this.positionValue = Math.min(this.columns().length - 1, this.positionValue + 1)
    this.render()
  }

  render () {
    const columns = this.columns()
    columns.forEach((column, i) => column.classList.toggle('hidden', i !== this.positionValue))
    this.positionTarget.textContent = columns.length > 0 ? `Column ${this.positionValue + 1} of ${columns.length}` : 'No columns yet'
  }

  columns () {
    return Array.from(this.columnsListTarget.children)
  }

  // Adding a blank row has nothing to preview yet; removing one does.
  dispatchChange () {
    this.element.dispatchEvent(new Event('input', { bubbles: true }))
  }
}
