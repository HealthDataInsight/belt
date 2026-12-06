import { Controller } from '@hotwired/stimulus'

// Streamed in with every preview: marks the regular-expression replace values the server couldn't
// compile (MappingsController#invalid_replace_patterns). Ruby's regexp syntax isn't JavaScript's,
// so the browser can't check them itself. Matched by value, so a row edited since is left alone.
export default class extends Controller {
  static values = { patterns: Array }

  connect () {
    document.querySelectorAll('[data-replace-index]').forEach((row) => {
      const input = row.querySelector('[name$="[from]"]')
      const invalid = row.querySelector('[name$="[match]"]').value === 'regexp' && this.patternsValue.includes(input.value)
      input.classList.toggle('hdi-input--error', invalid)
      input.title = invalid ? 'Not a valid regular expression' : ''
      if (invalid) input.setAttribute('aria-invalid', 'true')
      else input.removeAttribute('aria-invalid')
    })
  }
}
