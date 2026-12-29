// Play and seek the recording in the ticket. Usage:
// NODE_PATH=<folder with playwright> node evidence/gh119/demo/play.cjs [address of a synthetic preview]
// Google Chrome is necessary, because the Chromium of Playwright cannot play H.264.
const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const base = process.argv[2] || "http://localhost:4198"
assert.equal(new URL(base).hostname, "localhost")
const ticket = base + "/?cycle=all&view=all&item=example%2Forbit%2F41"

async function main() {
  const browser = await chromium.launch({channel: "chrome"})
  try {
    const context = await browser.newContext({viewport: {width: 390, height: 844}})
    let broken = false
    const parts = []
    await context.route("**/*", route => {
      const url = route.request().url()
      if (!url.startsWith(base + "/")) return route.abort()
      if (broken && url.includes("/evidence/")) return route.fulfill({status: 404, body: ""})
      return route.continue()
    })
    const page = await context.newPage()
    page.setDefaultTimeout(8000)
    page.on("response", r => { if (r.url().includes("/evidence/")) parts.push(r.status()) })
    const open = async () => {
      await page.goto(ticket)
      await page.locator(".phx-connected").first().waitFor()
      await page.locator("#watch-demo summary").click()
    }
    const video = page.locator("#watch-demo video")
    const alert = page.locator("#watch-demo [role=alert]")
    const plays = () => page.waitForFunction(() => {
      const v = document.querySelector("#watch-demo video")
      return v.videoWidth > 0 && v.currentTime > 0.2 && !v.error
    })

    await open()
    await video.evaluate(v => { v.muted = true; return v.play() })
    await plays()
    const [duration, width] = await video.evaluate(v => [v.duration, v.videoWidth])
    assert(duration > 2 && width === 960)
    const at = await video.evaluate((v, to) => new Promise(done => {
      v.pause()
      v.addEventListener("seeked", () => done(v.currentTime), {once: true})
      v.currentTime = to
    }), duration - 1)
    assert(Math.abs(at - (duration - 1)) < 0.2)
    assert(parts.length > 0 && parts.every(s => s === 206), parts.join())
    assert(await alert.isHidden())
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth))
    console.log(`PASS · play and seek to ${at.toFixed(1)} of ${duration.toFixed(1)} s · status ${[...new Set(parts)]}`)

    broken = true
    await open()
    await video.evaluate(v => { v.muted = true; v.play().catch(() => {}) })
    await alert.waitFor()
    assert.match(await alert.innerText(), /Recording unavailable/)
    broken = false
    await alert.getByRole("button", {name: "Try again"}).click()
    await plays()
    assert(await alert.isHidden())
    console.log("PASS · failure message and recovery with Try again")

    // The screenshot is in the result of the passing check.
    await page.locator("#evidence-timeline a[id^=open-]", {hasText: "replay test passed"}).click()
    const still = page.locator("[id^=still-]")
    await page.locator("details[id^=media-]", {has: still}).locator("summary").click()
    await page.waitForFunction(() => document.querySelector("[id^=still-] img").naturalWidth > 0)
    console.log("PASS · screenshot")
  } finally {
    await browser.close()
  }
}
main().catch(e => { console.error(e.message); process.exitCode = 1 })
