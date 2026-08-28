import { Controller } from "@hotwired/stimulus"

// Makes the source panel a drop target for a source data file. Plain text files are read
// client-side; .zip/.7z files are unpacked server-side (the browser can't unzip on its own
// without pulling in a JS archive library). Either way the result is dropped straight into the
// source textarea and an "input" event is dispatched so the existing auto-submit re-runs the
// preview.
export default class extends Controller {
  static targets = ["source"]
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
