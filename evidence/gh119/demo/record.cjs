// Record a real browser session on the read-only synthetic preview. Usage:
// NODE_PATH=<folder with playwright> node evidence/gh119/demo/record.cjs
// One browser. It only follows links. Then ffmpeg makes an H.264 file that a browser can seek.
const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const {execFileSync} = require("node:child_process")
const fs = require("node:fs")
const os = require("node:os")
const path = require("node:path")

const base = "http://localhost:4198"
const start = base + "/?cycle=all&view=all&item=example%2Forbit%2F41"
const size = {width: 960, height: 720}

async function main() {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "koba-record-"))
  const browser = await chromium.launch()
  try {
    const context = await browser.newContext({viewport: size, colorScheme: "light",
      reducedMotion: "reduce", recordVideo: {dir: temp, size}})
    // Only the preview can answer. No other site sees a request.
    await context.route("**/*", r => r.request().url().startsWith(base + "/") ? r.continue() : r.abort())
    const page = await context.newPage()
    page.setDefaultTimeout(8000)
    const opened = Date.now()
    await page.goto(start)
    await page.locator(".phx-connected").first().waitFor()
    const evidence = page.locator("#evidence")
    await evidence.scrollIntoViewIfNeeded()
    const cut = (Date.now() - opened) / 1000
    // These pauses let a person read the recording. They do not wait for the page.
    const read = () => page.waitForTimeout(1100)
    await read()
    const rows = page.locator("#evidence-timeline > li[data-state]")
    const failed = page.locator("#evidence-timeline > li[data-state=failed]", {hasText: "wrote the same row twice"})
    const passed = page.locator("#evidence-timeline > li[data-state=done]", {hasText: "replay test passed"})
    assert(await rows.count() >= 9)
    await failed.locator("a[id^=open-]").click()
    await page.locator("#evidence-timeline > li[data-state=failed][aria-current=step] #result-items").waitFor()
    await read()
    await passed.locator("a[id^=open-]").click()
    await page.locator("#evidence-timeline > li[data-state=done][aria-current=step] #result-items").waitFor()
    assert.match(await page.locator("#result-items").innerText(), /mise run verify/)
    await read()
    await page.screenshot({path: path.join(__dirname, "result.png")})
    await read()
    const video = page.video()
    await context.close()
    execFileSync("ffmpeg", ["-v", "error", "-y", "-ss", String(Math.max(0, cut - 0.3)), "-i", await video.path(),
      "-an", "-map_metadata", "-1", "-c:v", "libx264", "-preset", "medium", "-crf", "24", "-pix_fmt", "yuv420p",
      "-g", "25", "-movflags", "+faststart", path.join(__dirname, "demo.mp4")])
    console.log("PASS · recorded a failed check and its passing retry")
  } finally {
    await browser.close()
    fs.rmSync(temp, {recursive: true, force: true})
  }
}
main().catch(e => { console.error(e.message); process.exitCode = 1 })
