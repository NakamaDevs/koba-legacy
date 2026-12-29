// Run with Node and Playwright. Use one browser and one tab. Only local files are needed.
const { chromium } = require("playwright")
const assert = require("node:assert/strict")
const { pathToFileURL } = require("node:url")
const path = require("node:path")
const fs = require("node:fs")

async function check() {
  const url = pathToFileURL(path.join(__dirname, "results.html")).href
  const out = process.argv[2] || "tmp/gh119"
  fs.mkdirSync(out, {recursive: true})
  const browser = await chromium.launch()
  try {
    const page = await browser.newPage({ reducedMotion: "reduce", colorScheme: "light" })
    page.setDefaultTimeout(3000)
    const faults = []
    page.on("pageerror", e => faults.push(e.message))
    await page.route("**/*", route => {
      if (route.request().url().startsWith("file:")) return route.continue()
      faults.push("Unexpected network request")
      return route.abort()
    })
    const selected = () => page.locator("#views [aria-current='page']").innerText()
    const ids = () => page.locator("#results [data-key]").evaluateAll(rows => rows.map(row => row.dataset.key))
    const click = selector => page.locator(selector).first().click()
    const layout = async () => {
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth))
      assert(await page.evaluate(() => Array.from(document.querySelectorAll("dialog[open]")).every(el => el.scrollWidth <= el.clientWidth + 1)))
    }
    await page.goto(url)
    assert.equal(await selected(), "Changes")
    const initial = await ids()
    assert(initial.includes("studio-orbit") && initial.includes("lab-beacon"))
    assert.equal(initial.filter(x => x === "studio-orbit").length, 1)
    assert.equal(await page.getByRole("button", {name: /approve|start run|resume work|grant|renew|allow|trust|configure/i}).count(), 0)
    for (const width of [320, 390, 768, 1440]) {
      await page.setViewportSize({ width, height: width < 600 ? 844 : 920 })
      for (const view of ["changes", "cycle", "destinations"]) {
        await click("#view-" + view)
        await layout()
        if (view === "cycle") assert.equal(new Set(await ids()).size, 8)
        if (view === "destinations") {
          assert.match(await page.locator("#results").innerText(), /b2/)
          assert.match(await page.locator("#results").innerText(), /In review/)
          assert.match(await page.locator("#results").innerText(), /Unconfirmed/)
        }
        if ([390, 1440].includes(width)) {
          await page.screenshot({path: path.join(out, view + "-" + width + ".png")})
        }
        await click("#results [data-key='studio-orbit']")
        assert(await page.locator("#proof").isVisible())
        assert.match(await page.locator("#proof").innerText(), /300/)
        await layout()
        await click("#attempts summary")
        await click("#execution summary")
        const text = await page.locator("#proof").innerText()
        for (const word of ["Jido", "Rex", "microVM", "299", "300", "1.8.1"]) assert(text.includes(word), word)
        assert(!text.includes("Lab / Orbit"))
        await layout()
        await page.keyboard.press("Escape")
        assert(!(await page.locator("#proof").isVisible()))
        assert.equal(await page.evaluate(() => document.activeElement.dataset.key), "studio-orbit")
      }
    }
    await click("#view-changes")
    await click("#results [data-key='studio-orbit']")
    await click("#play-demo")
    await page.locator("#demo[data-finished=true]").waitFor({timeout: 9000})
    assert.match(await page.locator("#demo").innerText(), /300/)
    await page.screenshot({path: path.join(out, "proof-1440.png")})
    await click("#close-proof")
    await click("#view-cycle")
    await click("#filters")
    await page.locator("#workspace").selectOption("Lab")
    await page.locator("#search").fill("Orbit")
    assert.deepEqual(await ids(), ["lab-orbit"])
    await page.reload()
    assert.deepEqual(await ids(), ["lab-orbit"])
    await click("#results [data-key='lab-orbit']")
    assert(!((await page.locator("#proof").innerText()).includes("1.8.1")))
    await page.goBack()
    assert.deepEqual(await ids(), ["lab-orbit"])
    await click("#clear")
    assert.equal((await ids()).length, 8)
    await page.emulateMedia({colorScheme: "dark"})
    await page.setViewportSize({width:390,height:844})
    await click("#view-changes")
    await page.screenshot({path: path.join(out, "changes-dark-390.png")})
    await click("#results [data-key='studio-orbit']")
    await page.screenshot({path: path.join(out, "proof-dark-390.png")})
    await layout()
    assert.deepEqual(faults, [])
    console.log("PASS · 3 views × 4 widths · keyboard, proof, filters, history, isolation, offline demo")
  } finally {
    await browser.close()
  }
}
check().catch(error => { console.error(error.message); process.exitCode = 1 })
