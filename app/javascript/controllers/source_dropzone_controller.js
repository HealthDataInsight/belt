import { Controller } from "@hotwired/stimulus"

// Makes the source panel a drop target for a source data file. Plain text files are read
// client-side; .zip/.7z files are unpacked server-side (the browser can't unzip on its own
// without pulling in a JS archive library). Either way the result is dropped straight into the
// source textarea and an "input" event is dispatched so the existing auto-submit re-runs the
// preview. That one preview is also flagged (draft_mapping=1) so the server can propose a
// first-draft mapping from the column data when there's no mapping yet; the flag is cleared
// again as soon as that request completes, so ordinary edits never redraft.
export default class extends Controller {
  static targets = ["source", "draftField"]
  static values = { url: String }

  dragover(event) {
    event.preventDefault()
    this.element.classList.add("ring-2", "ring-inset", "ring-blue-400")
  }

  dragleave() {
    this.element.classList.remove("ring-2", "ring-inset", "ring-blue-400")
  }

  async drop(event) {
    event.preventDefault()
    this.element.classList.remove("ring-2", "ring-inset", "ring-blue-400")

    const file = event.dataTransfer.files[0]
    if (!file) return

    const text = /\.(zip|7z)$/i.test(file.name) ? await this.unpack(file) : await file.text()
    if (text === null) return

    this.draftFieldTarget.value = "1"
    this.element.closest("form").addEventListener("turbo:submit-end", () => { this.draftFieldTarget.value = "" }, { once: true })

    this.sourceTarget.value = text
    this.sourceTarget.dispatchEvent(new Event("input", { bubbles: true }))
  }

  async unpack(file) {
    const body = new FormData()
    body.append("file", file)

    const response = await fetch(this.urlValue, {
      method: "POST",
      body,
      headers: { "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]').content }
    })
    const text = await response.text()

    if (!response.ok) {
      alert(text)
      return null
    }
    return text
  }
}
