import { Controller } from '@hotwired/stimulus'

// Join separator only applies to the field mapping that leads the join (order 1).
export default class extends Controller {
  static targets = ['order', 'joinLabel']

  connect () {
    this.toggleJoin()
  }

  toggleJoin () {
    this.joinLabelTarget.classList.toggle('hidden', this.orderTarget.value !== '1')
  }
}
