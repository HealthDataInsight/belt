import { Controller } from "@hotwired/stimulus"

// Debounced auto-submit: re-run the mapping preview shortly after the user
// stops typing in either the source or mapping textarea.
export default class extends Controller {
  static values = { delay: { type: Number, default: 400 } }

  submit() {
    clearTimeout(this.timeout)
    this.timeout = setTimeout(() => this.element.requestSubmit(), this.delayValue)
  }
}
