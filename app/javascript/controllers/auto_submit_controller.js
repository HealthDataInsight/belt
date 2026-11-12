import { Controller } from '@hotwired/stimulus'

// Debounced auto-submit: re-run the mapping preview shortly after the user
// stops typing in either the source or mapping textarea.
export default class extends Controller {
  static values = { delay: { type: Number, default: 400 } }

  submit () {
    clearTimeout(this.timeout)
    this.timeout = setTimeout(() => this.element.requestSubmit(), this.delayValue) // DevSkim: ignore DS172411
  }

  // Editing YAML directly is often mid-syntax (an unclosed quote, a half-typed key) --
  // auto-running on every keystroke would surface transient parse errors and rebuild the
  // form from broken YAML. Bound on the yaml textarea itself so it runs before the event
  // bubbles up to this controller's form-level submit listener.
  ignore (event) {
    event.stopPropagation()
  }
}
