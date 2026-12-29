// Checks #116 in a real Chrome: a change of the server must not start an open panel again.
//   node evidence/gh116/check.mjs http://127.0.0.1:4199 "/path/to/chrome" [picture.png]
// It needs a trial Koba (never the one of the owner) that is the Erlang node trial116, with 8 open
// notifications, one computer, and the tickets of one repository. It marks some notifications as done.
import {execFileSync, spawn} from "node:child_process"
import {mkdtempSync, writeFileSync} from "node:fs"
import {tmpdir} from "node:os"
import {join} from "node:path"

const [address, chrome, picture] = process.argv.slice(2)
const profile = mkdtempSync(join(tmpdir(), "koba-gh116-"))
const browser = spawn(chrome, ["--headless=new", "--remote-debugging-port=0", `--user-data-dir=${profile}`,
  "--no-first-run", "--window-size=1200,420", "about:blank"], {stdio: ["ignore", "ignore", "pipe"]})
const wait = ms => new Promise(done => setTimeout(done, ms))
const port = await new Promise((done, fail) => {
  setTimeout(() => fail(new Error("Chrome did not start")), 15000).unref()
  browser.stderr.on("data", text => { const m = /127\.0\.0\.1:(\d+)/.exec(text); if (m) done(m[1]) })
})
const page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type === "page")
const socket = new WebSocket(page.webSocketDebuggerUrl)
await new Promise(done => socket.addEventListener("open", done))
let last = 0
const answers = new Map()
socket.addEventListener("message", ({data}) => { const m = JSON.parse(data); answers.get(m.id)?.(m) })
const send = (method, params = {}) => new Promise(done => {
  answers.set(++last, done); socket.send(JSON.stringify({id: last, method, params}))
})
const run = async expression => {
  const {result} = await send("Runtime.evaluate", {expression, awaitPromise: true, returnByValue: true})
  if (result.exceptionDetails) throw new Error(JSON.stringify(result.exceptionDetails.exception?.description))
  return result.result.value
}
const key = async (name, code, text) => {
  for (const type of ["keyDown", "keyUp"])
    await send("Input.dispatchKeyEvent", {type, key: name, code: name, windowsVirtualKeyCode: code, text: type === "keyDown" ? text : undefined})
}
// A change that comes from the server, and not from this page.
const server = code => execFileSync("elixir", ["--sname", `check${process.pid}`, "--rpc-eval", "trial116", code])
const go = async path => { await send("Page.navigate", {url: address + path}); await wait(2500); await run(watch) }
let failures = 0
const check = (name, good, more) => { if (!good) failures++; console.log(`${good ? "pass" : "FAIL"}  ${name}${more === undefined ? "" : `  (${more})`}`) }

const rows = `document.querySelectorAll("#notices-panel li[data-notice]").length`
const open = async () => { await run(`document.getElementById("notices-button").click()`); await wait(1200) }
const watch = `window.started = []; document.addEventListener("animationstart", e => started.push(e.target.dataset.part || e.target.id || e.target.tagName), true)`
try {
  await send("Page.enable")
  await send("Page.navigate", {url: address})
  await wait(3000)
  await run(watch)
  await open()
  check("the panel opens with its animation", (await run("started.length")) > 0, await run("started.join()"))
  check("the panel is a dialog", await run(`!!document.querySelector("#notices-panel [role=dialog][aria-modal=true]")`))

  await run(`started.length = 0; window.list = document.querySelector("#notices-panel ul"); list.scrollTop = 60`)
  const before = await run(rows), scroll = await run("list.scrollTop")
  await run(`document.querySelectorAll("#notices-panel [phx-click=notice-done]")[2].click()`)
  await wait(1500)
  check("Done removes one row", (await run(rows)) === before - 1 || before === 10, `${before} to ${await run(rows)}`)
  check("Done starts no animation", (await run("started.length")) === 0, await run("started.join()"))
  check("the scroll position stays", (await run("list.scrollTop")) === scroll, `${scroll} to ${await run("list.scrollTop")}`)

  await run(`started.length = 0; document.querySelectorAll("#notices-panel [phx-click=notice-done]")[1].focus()`)
  await key("Enter", 13, "\r")
  await wait(1500)
  const focus = await run(`document.activeElement.id || document.activeElement.tagName`)
  check("after Done from the keyboard, the focus is on the next Done", /^panel-done-/.test(focus), focus)
  check("Done from the keyboard starts no animation", (await run("started.length")) === 0)
  check("the panel is still a dialog", await run(`!!document.querySelector("#notices-panel [role=dialog][aria-modal=true]")`))
  if (picture) writeFileSync(picture, Buffer.from((await send("Page.captureScreenshot")).result.data, "base64"))

  const more = await run(rows)
  await run("started.length = 0")
  server('Koba.Notices.computer_gone(hd(Koba.Repo.all(Koba.Computers.Computer)).id)')
  await wait(1500)
  check("a new notification adds one row", (await run(rows)) === more + 1, `${more} to ${await run(rows)}`)
  check("a new notification starts no animation", (await run("started.length")) === 0)

  await key("Escape", 27)
  await wait(1000)
  check("Escape closes the panel", !(await run(`!!document.getElementById("notices-panel")`)))
  await open()
  await run(`document.querySelectorAll("#notices-panel [phx-click=notice-done]")[0].click()`)
  await wait(1000)
  for (const type of ["mousePressed", "mouseReleased"])
    await send("Input.dispatchMouseEvent", {type, x: 100, y: 200, button: "left", clickCount: 1})
  await wait(1000)
  check("a click outside closes the panel, also after Done", !(await run(`!!document.getElementById("notices-panel")`)))
  await open()
  await run(`document.querySelector("#notices-panel [data-part=close-trigger]").click()`)
  await wait(1000)
  check("the button Close closes the panel", !(await run(`!!document.getElementById("notices-panel")`)))

  await go("/tickets")
  await run(`document.querySelector("[phx-click=work-open]").click()`)
  await wait(1200)
  await run(`started.length = 0; document.querySelector("#start-work-form [value=rex]").focus(); document.querySelector("#start-work-form [value=rex]").click()`)
  await wait(1500)
  check("Start work shows the Rex server after a change", await run(`!!document.querySelector("#start-work-form [name='start[server]']")`))
  check("Start work starts no animation", (await run("started.length")) === 0, await run("started.join()"))
  check("Start work keeps the focus", (await run("document.activeElement.value")) === "rex", await run("document.activeElement.value || document.activeElement.tagName"))
  await key("Escape", 27)
  await wait(1000)
  check("Escape closes Start work", !(await run(`!!document.getElementById("start-work")`)))

  await go("/computers")
  await go(await run(`document.querySelector("a[href^='/computers/']").getAttribute("href")`))
  const shown = `!document.querySelector("#remove-computer [data-part=content]").hidden`
  check("Remove is closed at the start", !(await run(shown)))
  await run(`document.querySelector("#remove-computer [data-part=trigger]").click()`)
  await wait(1200)
  check("Remove opens", await run(shown))
  await run("started.length = 0")
  server('c = hd(Koba.Repo.all(Koba.Computers.Computer)); Koba.Repo.update!(Ecto.Changeset.change(c, name: "trial-renamed")); Koba.Computers.broadcast(:computers_changed)')
  await wait(1500)
  check("the page of the computer changes", await run(`document.querySelector("h1").textContent.includes("trial-renamed")`))
  check("Remove stays open", await run(shown))
  check("Remove starts no animation", (await run("started.length")) === 0, await run("started.join()"))
  // SaladUI turns Escape off for a question that asks the owner to confirm.
  await key("Escape", 27)
  await wait(600)
  check("Escape does not close Remove, as before", await run(shown))
  await run(`[...document.querySelectorAll("#remove-computer button")].find(b => b.textContent.trim() === "Cancel").click()`)
  await wait(1000)
  check("Cancel closes Remove", !(await run(shown)))
} finally { socket.close(); browser.kill() }
process.exit(failures ? 1 : 0)
