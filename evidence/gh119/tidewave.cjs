// K63-AC2. Use only the synthetic Phoenix preview. No agent or model call.
const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = "http://localhost:4198"
async function rpc(method, params = {}, headers = {}) {
  const res = await fetch(base + "/tidewave/mcp", {
    method: "POST",
    headers: {"content-type":"application/json",accept:"application/json, text/event-stream", ...headers},
    body: JSON.stringify({jsonrpc:"2.0", id: 1, method, params}), signal:AbortSignal.timeout(20000)
  })
  if (Object.keys(headers).length) return res.status
  assert.equal(res.status, 200)
  const msg = await res.json()
  assert(!msg.error)
  return msg.result
}

async function main() {
  const config = await (await fetch(base + "/tidewave/config")).json()
  assert.equal(config.project_name,"koba")
  assert.equal(config.framework_type,"phoenix")
  assert.equal(config.local_port,4198)
  const init = await rpc("initialize",{protocolVersion:"2025-03-26",capabilities:{},clientInfo:{name:"preview",version:"1.0"}})
  console.log(init.serverInfo)
  const tools = (await rpc("tools/list")).tools.map(t => t.name)
  console.log(tools)
  for (const name of ["get_source_location","browser_eval","get_logs","create_design_canvas"]) assert(tools.includes(name))
  const source = await rpc("tools/call",{name:"get_source_location",arguments:{reference:"KobaWeb.TicketLive"}})
  assert.match(source.content[0].text,/lib\/koba_web\/live\/ticket_live.ex/)
  assert.equal(await rpc("tools/list",{},{origin:"https://example.test"}),403)
  assert.equal(await rpc("tools/list",{},{"x-forwarded-for":"127.0.0.1"}),404)
  console.log("Origin and proxy checks passed.")
  const browser = await chromium.launch()
  try {
    const tab = await browser.newPage()
    const js = tab.waitForResponse(r=>r.url()==="https://tidewave.ai/tc/toolbar.js")
    await tab.goto(base + "/tickets/example/orbit/41")
    await tab.locator(".phx-connected").first().waitFor()
    assert((await js).ok())
    assert(await tab.locator('meta[name="tidewave:config"]').count())
    assert(await tab.locator('[data-phx-loc]').count())
    await tab.screenshot({path:"tmp/gh119/toolbar.png"})
    console.log("HEEx source locations and the toolbar script are present.")
    // Use the owner's open Tidewave Connect page. A new headless profile has no vendor session.
    const help = await rpc("tools/call",{name:"browser_eval",arguments:{action:"help"}})
    if (help.isError) throw Error(help.content[0].text.slice(0,160))
    assert.match(help.content[0].text,/browser\.snapshot/)
    console.log("Tidewave Connect answered the browser tool.")
  } finally {await browser.close()}
}
main().catch(e=>{console.error(e.message);process.exitCode=1})
