import { Controller } from '@hotwired/stimulus'

// Makes the source panel a drop target for a source data file. The whole file is always
// uploaded to the server (MappingsController#source_upload), which unpacks .zip/.7z archives
// (the browser can't do that itself) and caches the resulting text to a per-session tmp file --
// only a bounded sample of it ever comes back, since a large drop landing whole in the
// textarea/DOM is what grinds the tab to a halt. The row-limit selects (kind: top/bottom/random,
// count: 10/50/100) re-sample from that same server-side cache (#source_sample) without
// re-uploading anything. Either way, the result is dropped straight into the source textarea and
// an "input" event is dispatched so the existing auto-submit re-runs the preview. That one
// preview is also flagged (draft_mapping=1) so the server can propose a first-draft mapping from
// the column data when there's no mapping yet; the flag is cleared again as soon as that request
// completes, so ordinary edits never redraft.
//
// Uploads and re-samples can overlap, so only the newest request's response is ever applied
// (#latestRequest), and the selects are disabled while an upload is in flight, since a re-sample
// then would read the previous file's cache.
export default class extends Controller {
  static targets = ['source', 'draftField', 'sampleKind', 'sampleCount']
  static values = { url: String, sampleUrl: String }
  #latestRequest = 0

  dragover (event) {
    event.preventDefault()
    this.element.classList.add('ring-2', 'ring-inset', 'ring-blue-400')
  }

  dragleave () {
    this.element.classList.remove('ring-2', 'ring-inset', 'ring-blue-400')
  }

  async drop (event) {
    event.preventDefault()
    this.element.classList.remove('ring-2', 'ring-inset', 'ring-blue-400')

    const file = event.dataTransfer.files[0]
    if (!file) return

    const body = new FormData()
    body.append('file', file)

    const request = ++this.#latestRequest
    const selectsWereDisabled = this.sampleKindTarget.disabled
    this.sampleKindTarget.disabled = true
    this.sampleCountTarget.disabled = true

    let response, text
    try {
      response = await fetch(this.urlValue, { method: 'POST', body, headers: { 'X-CSRF-Token': csrfToken() } })
      text = await response.text()
    } finally {
      // Until it succeeds, an upload leaves the server's cache as it was, so re-sampling works as before.
      if (request === this.#latestRequest) {
        this.sampleKindTarget.disabled = selectsWereDisabled
        this.sampleCountTarget.disabled = selectsWereDisabled
      }
    }
    if (request !== this.#latestRequest) return
    if (!response.ok) {
      window.alert(text)
      return
    }

    this.draftFieldTarget.value = '1'
    this.element.closest('form').addEventListener('turbo:submit-end', () => { this.draftFieldTarget.value = '' }, { once: true })

    // Reset to the same default the server just sampled with (matches the selects' own HTML
    // `selected` options), rather than carrying over a mode picked for a previously dropped file.
    this.sampleKindTarget.disabled = false
    this.sampleCountTarget.disabled = false
    this.sampleKindTarget.value = 'top'
    this.sampleCountTarget.value = '50'
    this.sourceTarget.value = text
    this.sourceTarget.dispatchEvent(new Event('input', { bubbles: true }))
  }

  async sample () {
    const mode = `${this.sampleKindTarget.value}-${this.sampleCountTarget.value}`
    const body = new URLSearchParams({ mode })
    const request = ++this.#latestRequest
    const response = await fetch(this.sampleUrlValue, { method: 'POST', body, headers: { 'X-CSRF-Token': csrfToken() } })
    const text = await response.text()
    if (request !== this.#latestRequest) return

    // Belt-and-braces: a sample change should never propose a fresh draft mapping over
    // whatever's in the Form/YAML panes, even if it lands while a just-dropped file's own
    // draft_mapping=1 flag hasn't been reset yet (drop() only clears it once that earlier
    // request's turbo:submit-end fires).
    this.draftFieldTarget.value = ''

    // Never overwrite the source pane (and its hand edits) with an error page or a lost-cache 404.
    if (!response.ok) {
      window.alert(response.status === 404 ? text : `Couldn't re-sample (${response.status} ${response.statusText})`)
      return
    }

    this.sourceTarget.value = text
    this.sourceTarget.dispatchEvent(new Event('input', { bubbles: true }))
  }
}

function csrfToken () {
  return document.querySelector('meta[name="csrf-token"]').content
}
