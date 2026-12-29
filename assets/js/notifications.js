// The notifications of the browser (#87). They work only while a page of Koba is open: no service worker
// and no Web Push. The server sends the event "notify" to each open page, with a tag, a title, a text
// without private content, and a path of Koba.
//
// A browser shows a notification only when the owner allowed it there with the button, and did not remove
// it. Two pages of one browser show one notification: the first page that takes the tag shows it.

const OFF = "koba:notify:off"
const SHOWN = "koba:notify:shown"
const KEPT = 50

const supported = () => "Notification" in window && window.isSecureContext
const removed = () => localStorage.getItem(OFF) === "1"
const allowed = () => supported() && Notification.permission === "granted" && !removed()

// The other pages hear which tags are taken, also when the storage is not there.
const channel = "BroadcastChannel" in window ? new BroadcastChannel("koba-notify") : null
const heard = new Set()
channel?.addEventListener("message", ({data}) => {
  if (typeof data?.taken === "string") heard.add(data.taken)
  if (data?.changed) window.dispatchEvent(new Event("koba:notify-changed"))
})

function shown() {
  try {
    const list = JSON.parse(localStorage.getItem(SHOWN) || "[]")
    return Array.isArray(list) ? list.filter(tag => typeof tag === "string") : []
  } catch {
    return []
  }
}

// True for the one page that shows this tag.
function take(tag) {
  if (heard.has(tag)) return false
  const list = shown()
  if (list.includes(tag)) return false
  try {
    localStorage.setItem(SHOWN, JSON.stringify([...list, tag].slice(-KEPT)))
  } catch {
    // Without storage, the tag of the notification itself still keeps one on the screen.
  }
  heard.add(tag)
  channel?.postMessage({taken: tag})
  return true
}

// Only one page at a time reads and writes the list. An old browser has no locks, and then the same tag
// lets the second notification replace the first one.
function once(tag, show) {
  if (navigator.locks?.request) {
    navigator.locks.request("koba-notify", () => {
      if (take(tag)) show()
    })
  } else if (take(tag)) {
    show()
  }
}

// Only a path of Koba, never another site.
function safePath(path) {
  return typeof path === "string" && path.startsWith("/") && !path.startsWith("//") ? path : "/notifications"
}

function show({tag, title, body, path}) {
  const notification = new Notification(String(title || "Koba"), {body: String(body || ""), tag})
  notification.addEventListener("click", () => {
    window.focus()
    notification.close()
    window.location.assign(safePath(path))
  })
}

window.addEventListener("phx:notify", ({detail}) => {
  if (!allowed() || typeof detail?.tag !== "string") return
  try {
    once(detail.tag, () => show(detail))
  } catch {
    // A browser can refuse a notification, for example on a phone. The page still has it.
  }
})

function changed() {
  channel?.postMessage({changed: true})
  window.dispatchEvent(new Event("koba:notify-changed"))
}

// The part "This browser" of the page Notifications.
export const BrowserNotices = {
  mounted() {
    this.state = this.el.querySelector("[data-notify-state]")
    this.allow = this.el.querySelector("[data-notify-allow]")
    this.again = this.el.querySelector("[data-notify-try]")
    this.remove = this.el.querySelector("[data-notify-remove]")
    this.draw = () => this.render()

    // The browser asks only after this click.
    this.allow.addEventListener("click", async () => {
      localStorage.removeItem(OFF)
      if (supported() && Notification.permission === "default") {
        try {
          await Notification.requestPermission()
        } catch {
          // The text below says what the browser decided.
        }
      }
      changed()
    })
    this.remove.addEventListener("click", () => {
      localStorage.setItem(OFF, "1")
      changed()
    })
    this.again.addEventListener("click", () => this.pushEvent("notify-try", {}))

    window.addEventListener("koba:notify-changed", this.draw)
    window.addEventListener("storage", this.draw)
    this.render()
  },
  updated() {
    this.render()
  },
  destroyed() {
    window.removeEventListener("koba:notify-changed", this.draw)
    window.removeEventListener("storage", this.draw)
  },
  render() {
    const browser = this.el.dataset.by === "browser"
    let text
    let button = null

    if (!("Notification" in window)) {
      text = "This browser cannot show notifications."
    } else if (!window.isSecureContext) {
      text = "This address is not secure, so the browser shows no notifications. Use localhost or an HTTPS address."
    } else if (Notification.permission === "denied") {
      text = "This browser blocks the notifications of this address. Change it in the settings of the browser."
    } else if (Notification.permission === "granted" && !removed()) {
      text = browser
        ? "Allowed. This browser shows the notifications while a page of Koba is open."
        : "Allowed, but the setting above selects macOS, so this browser shows nothing now."
      button = "remove"
    } else {
      text = removed()
        ? "Removed. This browser shows nothing."
        : "Not allowed. This browser shows nothing."
      button = "allow"
    }

    this.state.textContent = text
    this.allow.hidden = button !== "allow"
    this.remove.hidden = button !== "remove"
    this.again.hidden = button !== "remove"
  },
}
