// An open dialog or panel stays as it is when the server changes its content.
// SaladUI builds a component again after each change, and LiveView removes the attributes that only the
// browser has. Together they started the opening animation again, and moved the focus to the top.
import Dialog from "salad_ui/components/dialog"

const own = ["data-state", "hidden", "role", "aria-hidden", "aria-modal", "aria-labelledby", "aria-describedby", "aria-label"]
const parts = "[data-component=dialog], [data-component=dialog] [data-part]"
const targets = "a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled])"

// LiveView calls this before it changes an element.
export const keepDialog = (from, to) => {
  if (!from.matches(parts) || from.closest("[phx-hook]")?.dataset.component !== "dialog") return
  for (const name of own) {
    if (from.hasAttribute(name)) to.setAttribute(name, from.getAttribute(name))
    else to.removeAttribute(name)
  }
}

Dialog.prototype.beforeUpdate = function () {
  const all = this.state === "open" ? [...this.contentPanel.querySelectorAll(targets)] : []
  this.focusAt = all.indexOf(document.activeElement)
}

Dialog.prototype.skipReinitialize = function (el) {
  if (el.getAttribute("data-options") !== this._optionsRaw) return false
  if (el.getAttribute("data-event-mappings") !== this._eventMappingsRaw) return false
  if (this.getPart("content-panel") !== el.querySelector("[data-part=content-panel]")) return false
  // The element with the focus can be gone, for example the button "Done" of a row. Its follower gets the focus.
  if (this.focusAt >= 0 && !this.contentPanel.contains(document.activeElement)) {
    const all = [...this.contentPanel.querySelectorAll(targets)]
    const next = all[Math.min(this.focusAt, all.length - 1)]
    ;(next || this.content).focus()
  }
  return true
}
