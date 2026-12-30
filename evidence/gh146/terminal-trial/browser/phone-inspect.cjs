const { chromium, devices } = require('playwright');
const sleep = ms => new Promise(r => setTimeout(r, ms));
(async () => {
  const browser = await chromium.launch(); const ctx = await browser.newContext({ ...devices['iPhone 13'] });
  const page = await ctx.newPage(); await page.goto('http://127.0.0.1:4877/inspect'); await sleep(800);
  await page.tap('#show'); await sleep(500);
  const hex = async () => ((await page.locator('[data-screen]').innerText()).match(/(<[0-9a-f]{2}>)+\s*$/) || [''])[0].trim();
  const out = {}; const times = [];
  for (const key of ['escape', 'up', 'down', 'enter', '1']) {
    const before = await hex(); const t0 = Date.now(); await page.tap(`button[data-key="${key}"]`);
    await page.waitForFunction(b => { const m = document.querySelector('[data-screen]').innerText.match(/(<[0-9a-f]{2}>)+\s*$/); return m && m[0].trim() !== b; }, before, { timeout: 5000 });
    times.push(Date.now() - t0); out[key] = (await hex()).slice(before.length);
  }
  out.tap_to_display_ms = times; await browser.close(); console.log(JSON.stringify(out, null, 1));
  require('fs').writeFileSync(process.env.OUT, JSON.stringify(out, null, 1));
})();
