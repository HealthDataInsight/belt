import { Controller } from '@hotwired/stimulus'

// Join separator only applies to the field mapping that leads the join (order 1).
// Replace rows are added from a server-rendered <template>, like mapping_builder_controller's rows.
export default class extends Controller {
  static targets = ['order', 'joinLabel', 'replaceList', 'replaceTemplate']

  connect () {
    this.toggleJoin()
    // Counted before any removal, so a new row's index never repeats a remaining row's.
    this.replaceIndex = this.hasReplaceListTarget ? this.replaceListTarget.children.length : 0
  }

  toggleJoin () {
    this.joinLabelTarget.classList.toggle('hidden', this.orderTarget.value !== '1')
  }

  addReplace () {
    const html = this.replaceTemplateTarget.innerHTML.replaceAll('__REPLACE__', this.replaceIndex++)
    this.replaceListTarget.insertAdjacentHTML('beforeend', html)
  }

  // Adding a blank row has nothing to preview yet; removing one does.
  removeReplace (event) {
    event.currentTarget.closest('[data-replace-index]').remove()
    this.element.dispatchEvent(new Event('input', { bubbles: true }))
  }
}
