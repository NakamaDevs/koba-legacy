import { Socket } from "../deps/phoenix/priv/static/phoenix.mjs"
import { LiveSocket } from "../deps/phoenix_live_view/priv/static/phoenix_live_view.esm.js"
import { GhosttyTerminal } from "../deps/ghostty/priv/ts/hook.ts"

const csrf = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, { hooks: { GhosttyTerminal }, params: { _csrf_token: csrf } })
liveSocket.connect()
window.liveSocket = liveSocket
