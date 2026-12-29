// A clear mark when the page has no connection to Koba (#135). The texts of the page are then old: the mark
// says so, with the time of the last good contact, until the connection is there again. The page never
// tries another address.

const DELAY = 1500

const clock = time => new Date(time).toLocaleTimeString([], {hour: "2-digit", minute: "2-digit", second: "2-digit"})

function age(time) {
  const seconds = Math.max(0, Math.round((Date.now() - time) / 1000))
  if (seconds < 60) return "less than a minute ago"
  const minutes = Math.floor(seconds / 60)
  if (minutes < 60) return minutes === 1 ? "1 minute ago" : `${minutes} minutes ago`
  const hours = Math.floor(minutes / 60)
  return hours === 1 ? "1 hour ago" : `${hours} hours ago`
}

export function watchConnection(liveSocket) {
  const socket = liveSocket.socket
  let last = Date.now()
  let lost = false
  let leaving = false
  let wait = null
  let tick = null

  const draw = () => {
    const mark = document.getElementById("stale-data")
    document.documentElement.toggleAttribute("data-stale", lost)
    if (!mark) return
    mark.hidden = !lost
    if (!lost) return
    const time = mark.querySelector("[data-stale-time]")
    if (time) {
      time.dateTime = new Date(last).toISOString()
      time.textContent = `${clock(last)} (${age(last)})`
    }
  }

  const good = () => {
    last = Date.now()
    clearTimeout(wait)
    wait = null
    if (!lost) return
    lost = false
    clearInterval(tick)
    draw()
  }

  // A short break, for example a new page, is not a loss.
  const bad = () => {
    if (lost || wait || leaving) return
    wait = setTimeout(() => {
      wait = null
      if (socket.isConnected()) return
      lost = true
      draw()
      tick = setInterval(draw, 10_000)
    }, DELAY)
  }

  socket.onOpen(good)
  // Each answer of the server, also to the regular heartbeat, is a good contact.
  socket.onMessage(() => {
    last = Date.now()
    if (lost) good()
  })
  socket.onClose(bad)
  socket.onError(bad)
  window.addEventListener("offline", bad)
  window.addEventListener("pagehide", () => {
    leaving = true
  })
  window.addEventListener("pageshow", () => {
    leaving = false
  })
  // A new page of Koba has a new mark, and it must show the same state.
  window.addEventListener("phx:page-loading-stop", draw)
}
