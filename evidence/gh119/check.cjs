// Run with Playwright and the dedicated preview in preview.exs.
const { chromium } = require("playwright")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const base = process.env.KOBA_PREVIEW === "1" ? "http://localhost:4198" : "http://localhost:4197"
const out = process.argv[2] || "tmp/gh119"
fs.mkdirSync(out, {recursive: true})

async function main() {
  const browser = await chromium.launch({headless: true})
  try {
    const context = await browser.newContext({locale: "en-US", reducedMotion: "reduce"})
    const page = await context.newPage()
    page.setDefaultTimeout(35000)
    const errors = []
    page.on("pageerror", e => errors.push(e.message))
    await context.route("**/*", route => route.request().url().startsWith(base + "/") ? route.continue() : route.abort())
    const live = async () => {
      await page.waitForSelector(".phx-connected")
      await page.evaluate(() => document.fonts.ready)
    }
    const fit = async label => {
      const result = await page.evaluate(() => {
        const root = document.documentElement
        const area = document.querySelector("#daily-links")
        return {width: root.clientWidth, content: root.scrollWidth,
          nav: [area.clientWidth, area.scrollWidth],
          current: document.querySelectorAll("header [aria-current=page]").length}
      })
      console.log(label, result)
      assert(result.content <= result.width + 1, label + " page overflow")
      assert(result.nav[1] <= result.nav[0] + 1, label + " daily links overflow")
      assert.equal(result.current, 1)
    }
    const capture = async name => {
      await page.screenshot({path: path.join(out, name + ".png"), animations: "disabled"})
    }
    const width = async n => {
      await page.setViewportSize({width:n, height:n === 1440 ? 950 : n === 844 ? 390 : 860})
    }
    const visit = async route => {
      const r = await page.goto(base + route, {waitUntil:"domcontentloaded"})
      assert.equal(r.status(), 200)
      await live()
    }
    await width(1440)
    await visit("/")
    await page.waitForSelector("#cycle-priorities li")
    assert.equal(await page.locator("#cycle-priorities li").count(), 3)
    assert.equal(await page.locator("#old-drafts li").count(), 3)
    for (const n of [1440, 768, 390, 320, 844]) {
      await width(n)
      await fit("Home")
      if ([1440,390].includes(n)) await capture("home-" + n)
      await page.locator("#menu-button").focus()
      await page.keyboard.press("Enter")
      await page.waitForSelector("#more-pages:popover-open")
      await page.keyboard.press("Tab")
      assert(await page.evaluate(() => document.querySelector("#more-pages").contains(document.activeElement)))
      if (n === 390) await capture("menu-390")
      await page.keyboard.press("Escape")
      await page.waitForSelector("#more-pages", {state:"hidden"})
      assert.equal(await page.evaluate(() => document.activeElement.id), "menu-button")
    }
    await width(390)
    await page.click("#drafts-more")
    await page.waitForSelector("#old-drafts li:nth-child(4)")
    await page.click("#menu-button")
    await page.click("#more-pages [href='/repositories']")
    await page.waitForSelector("#repository-setup")
    await live()
    assert(!await page.isVisible("#more-pages"))
    await page.click("#repository-setup summary")
    await page.fill("#preview-repository", "example/atlas")
    await page.waitForSelector("#preview-path")
    await page.click("#preview-submit")
    await page.waitForSelector("#preview-error")
    await page.selectOption("#preview-path", "experiments/atlas")
    await page.click("#preview-submit")
    await page.waitForSelector("#preview-json")
    const json = await page.textContent("#preview-json")
    assert.equal(JSON.parse(json).path, "experiments/atlas")
    await page.evaluate(() => {
      // Record just this write. Never replace the user's system clipboard.
      Object.defineProperty(navigator, "clipboard", {value:{writeText: async value => {window.copiedEntry = value}}})
    })
    await page.click("#preview-copy")
    await page.waitForFunction(() => document.querySelector("#preview-copied").textContent === "Copied")
    assert.equal(await page.evaluate(() => window.copiedEntry), json)
    for (const n of [320, 390, 768, 1440]) {
      await width(n)
      await fit("Setup")
      await page.evaluate(() => window.scrollTo(0, 0))
      if ([390,1440].includes(n)) await capture("setup-" + n)
    }
    await page.click("#preview-clear")
    await page.waitForSelector("#preview-json",{state:"detached"})
    await page.fill("#preview-repository","example/orbit")
    await page.waitForSelector("#preview-path")
    await page.click("#preview-submit")
    await page.waitForSelector("#preview-json")
    assert.equal(JSON.parse(await page.textContent("#preview-json")).default_branch, "trunk")
    await page.fill("#preview-repository","example/new")
    await page.waitForSelector("#preview-json",{state:"detached"})
    await visit("/computers")
    await page.waitForSelector("#target-rows li")
    for (const n of [1440, 768, 390, 320]) {
      await width(n)
      await fit("Computers")
      if ([1440,390].includes(n)) await capture("nodes-" + n)
    }
    await page.selectOption("#target-root","lab")
    await page.waitForFunction(() => document.querySelectorAll("#target-rows li").length === 1)
    await page.fill("#target-name", "missing")
    await page.waitForSelector("#targets-empty")
    await page.click("#targets-reset")
    await page.waitForFunction(() => document.querySelectorAll("#target-rows li").length === 4)
    assert.equal(await page.inputValue("#target-name"), "")
    assert.deepEqual(errors, [])
    console.log("Browser checks passed")
  } finally { await browser.close() }
}
main().catch(e => { console.error(e); process.exitCode = 1 })
