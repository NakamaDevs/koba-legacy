// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/koba"
import topbar from "../vendor/topbar"
import SaladUI from "salad_ui"
import {keepDialog} from "./dialog"
import "salad_ui/components/dropdown_menu"
import {RepositoryMenu} from "./repository_menu"
import {BrowserNotices} from "./notifications"
import {watchConnection} from "./stale"
import {Passkey, watchPasskeySignIn} from "./passkey"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
// A server refuses long polling, because its requests have no `Origin`. See decision 9 of K36.
const server = document.querySelector("meta[name='koba-server']")

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: server ? undefined : 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, SaladUI: SaladUI.SaladUIHook, RepositoryMenu, BrowserNotices, Passkey},
  dom: {onBeforeElUpdated: keepDialog},
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// The server says where the focus goes after an answer, because the button is then gone.
// An answer from another page can also remove the button.
window.addEventListener("phx:focus-on", ({detail}) => {
  const target = document.getElementById(detail.id) || document.getElementById("agent-state")
  target?.focus()
})

window.addEventListener("koba:copy-entry", async () => {
  const entry = document.getElementById("preview-json")
  const feedback = document.getElementById("preview-copied")
  if (!entry || !feedback) return
  try {
    await navigator.clipboard.writeText(entry.textContent)
    feedback.textContent = "Copied"
  } catch {
    window.getSelection()?.selectAllChildren(entry)
    feedback.textContent = "Use Copy on the selected text."
  }
})

// Says on the page when the connection to Koba is lost, so nobody acts on old data.
watchConnection(liveSocket)
watchPasskeySignIn()

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}

