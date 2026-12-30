const { chromium, devices } = require('playwright');
const fs = require('fs');
const BASE = 'http://127.0.0.1:4877';
const BEAT = process.env.BEAT;
const sleep = ms => new Promise(r => setTimeout(r, ms));
const stats = a => { const x=[...a].sort((p,q)=>p-q); const q=p=>x[Math.max(0,Math.ceil(x.length*p)-1)];
  return { n:x.length, median_ms:+q(0.5).toFixed(1), p95_ms:+q(0.95).toFixed(1), min_ms:+x[0].toFixed(1), max_ms:+x[x.length-1].toFixed(1) }; };
const text = page => page.evaluate(() => document.body.innerText);
const waitText = (page, re, t=10000) => page.waitForFunction(s => new RegExp(s).test(document.body.innerText), re, { timeout: t });
// The age of each new T line at the moment the page shows it.
const ages = (page, n, t=60000) => page.evaluate(([n,t]) => new Promise(res => {
  const seen = new Set(), out = []; let first = true;
  const look = () => { const now = Date.now(); const m = document.body.innerText.match(/T\d{13}/g) || [];
    for (const s of m) if (!seen.has(s)) { seen.add(s); if (!first) out.push(now - Number(s.slice(1))); }
    first = false; if (out.length >= n) { ob.disconnect(); res(out); } };
  const ob = new MutationObserver(look); ob.observe(document.body, {subtree:true, childList:true, characterData:true}); look();
  setTimeout(() => { ob.disconnect(); res(out); }, t);
}), [n,t]);

(async () => {
  const out = {};
  const browser = await chromium.launch();
  out.browser = browser.version();
  // 1. Option A, key to display.
  let page = await browser.newPage();
  await page.goto(BASE + '/term?cmd=echo'); await sleep(1500); await page.click('#term');
  const lat = [];
  const chars = 'abcdefghijklmnopqrstuvwxyz0123456789abcd';
  let typed = '';
  for (const c of chars) {
    typed += c;
    const p = page.evaluate(target => new Promise(res => {
      let t0 = null;
      const kd = () => { t0 = performance.now(); };
      window.addEventListener('keydown', kd, {capture:true, once:true});
      const ok = () => document.getElementById('term').innerText.replace(/\s/g,'').includes(target);
      const ob = new MutationObserver(() => { if (t0 !== null && ok()) { ob.disconnect(); res(performance.now() - t0); } });
      ob.observe(document.getElementById('term'), {subtree:true, childList:true, characterData:true});
      setTimeout(() => { ob.disconnect(); res(-1); }, 5000);
    }), typed);
    await sleep(20); await page.keyboard.press(c); lat.push(await p); await sleep(60);
  }
  out.a_key_to_display = stats(lat.filter(x => x >= 0)); out.a_key_timeouts = lat.filter(x => x < 0).length;
  await page.close();
  // 2. Option A, new line to display.
  page = await browser.newPage(); await page.goto(BASE + '/term?cmd=ticks'); await waitText(page, 'T\\d{13}');
  out.a_line_to_display = stats(await ages(page, 30)); await page.close();
  // 3. Option B, one click to display, and the age of the newest line at that moment.
  page = await browser.newPage(); await page.goto(BASE + '/inspect'); await sleep(800);
  const click = [], age = [];
  for (let i = 0; i < 20; i++) {
    const r = await page.evaluate(() => new Promise(res => {
      const t0 = performance.now();
      const ob = new MutationObserver(() => { const m = document.body.innerText.match(/T\d{13}/g); if (!m) return; ob.disconnect();
        res([performance.now() - t0, Date.now() - Number(m[m.length-1].slice(1))]); });
      ob.observe(document.body, {subtree:true, childList:true, characterData:true});
      document.getElementById('show').click(); setTimeout(() => res([-1,-1]), 5000);
    }));
    click.push(r[0]); age.push(r[1]); await sleep(650);
  }
  out.b_click_to_display = stats(click.filter(x => x >= 0)); out.b_newest_line_age_at_click = stats(age.filter(x => x >= 0));
  out.b_updates_without_click_in_5s = await page.evaluate(() => new Promise(res => { let n = 0;
    const ob = new MutationObserver(() => n++); ob.observe(document.body, {subtree:true, childList:true, characterData:true});
    setTimeout(() => { ob.disconnect(); res(n); }, 5000); }));
  await page.close();
  // 3b. Option B with a timed read.
  for (const ms of [1000, 250]) {
    page = await browser.newPage(); await page.goto(BASE + '/inspect?ms=' + ms); await waitText(page, 'T\\d{13}');
    out['b_timed_read_' + ms + 'ms_line_to_display'] = stats(await ages(page, 30)); await page.close();
  }
  // 4. Phone-size viewport, option A.
  const ctx = await browser.newContext({ ...devices['iPhone 13'] });
  page = await ctx.newPage(); await page.goto(BASE + '/term?cmd=keys'); await sleep(1500);
  const m = {};
  m.viewport = page.viewportSize();
  m.focus_before_tap = await page.evaluate(() => document.activeElement && document.activeElement.tagName);
  const box = await page.locator('#term').boundingBox();
  await page.touchscreen.tap(box.x + 40, box.y + 40); await sleep(300);
  m.focus_after_tap = await page.evaluate(() => document.activeElement && document.activeElement.tagName);
  const press = async (name, f) => { const before = (await text(page)).replace(/\s/g,''); await f(); await sleep(500);
    const after = (await text(page)).replace(/\s/g,''); m[name] = after.startsWith(before) ? after.slice(before.length) : after; };
  await press('Escape', () => page.keyboard.press('Escape'));
  await press('Control+c', () => page.keyboard.press('Control+c'));
  await press('ArrowUp', () => page.keyboard.press('ArrowUp'));
  await press('ArrowLeft', () => page.keyboard.press('ArrowLeft'));
  await press('Tab', () => page.keyboard.press('Tab'));
  m.focus_after_tab = await page.evaluate(() => document.activeElement && document.activeElement.tagName);
  await press('letter_with_keydown', () => page.keyboard.press('x'));
  await press('text_without_keydown', () => page.keyboard.insertText('y'));
  m.buttons_on_page = await page.locator('button').count();
  m.wider_than_viewport = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
  m.columns_shown = await page.evaluate(() => { const p = document.querySelector('#term pre'); return p ? Math.max(...p.innerText.split('\n').map(l => l.length)) : null; });
  await page.screenshot({ path: process.env.SHOTS + '/phone-browser-terminal.png' });
  out.phone_a = m; await page.close();
  // 4b. Phone-size viewport, option B: the page has key buttons, the same set as Koba.
  page = await ctx.newPage(); await page.goto(BASE + '/inspect'); await sleep(800);
  await page.tap('#show'); await sleep(500);
  out.phone_b = { buttons: await page.locator('button[data-key]').evaluateAll(a => a.map(b => b.dataset.key)),
    wider_than_viewport: await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth) };
  await page.screenshot({ path: process.env.SHOTS + '/phone-inspect-pane.png' });
  await page.close(); await ctx.close();
  // 5. Connection drop, option A.
  const beats = () => fs.existsSync(BEAT) ? fs.readFileSync(BEAT, 'utf8').trim().split('\n').map(Number) : [];
  page = await browser.newPage(); await page.goto(BASE + '/term?cmd=beat'); await waitText(page, 'T\\d{13}'); await sleep(2000);
  const r = {}; const before = (await text(page)).match(/T\d{13}/g);
  await page.evaluate(() => window.liveSocket.disconnect()); const tDrop = Date.now();
  await sleep(5000);
  r.shown_during_drop_changed = ((await text(page)).match(/T\d{13}/g) || []).pop() !== before[before.length-1];
  const b1 = beats(); r.program_writes_after_drop_plus_1s = b1.filter(t => t > tDrop + 1000).length;
  r.last_program_write_after_drop_ms = b1[b1.length-1] - tDrop;
  const t0 = Date.now(); await page.evaluate(() => window.liveSocket.connect());
  const fresh = (last, t) => page.waitForFunction(last => { const m = document.body.innerText.match(/T\d{13}/g) || []; return m.some(s => Number(s.slice(1)) > last); }, last, { timeout: t });
  try { await fresh(tDrop + 4000, 15000); r.reconnect_to_new_line_ms = Date.now() - t0; }
  catch (e) {
    r.reconnect_to_new_line_ms = 'no new line in 15 s';
    r.socket_connected_again = await page.evaluate(() => window.liveSocket.isConnected());
    r.shown_after_return = ((await text(page)).match(/T\d{13}/g) || []).length + ' old lines, no new line';
    r.program_writes_after_return = beats().filter(t => t > t0).length;
    const t1 = Date.now(); await page.reload(); await fresh(t1, 15000); r.reload_to_new_line_ms = Date.now() - t1;
  }
  const after = (await text(page)).match(/T\d{13}/g) || [];
  r.old_lines_still_shown = before.filter(s => after.includes(s)).length; r.old_lines_before_drop = before.length;
  r.first_line_after_return_is_new_program = after.length ? Number(after[0].slice(1)) > tDrop : null;
  out.drop_a = r; await page.close();
  // 5b. Connection drop, option B with a timed read. The program is in Rex.
  page = await browser.newPage(); await page.goto(BASE + '/inspect?ms=1000'); await waitText(page, 'T\\d{13}'); await sleep(1500);
  const rb = {};
  await page.evaluate(() => window.liveSocket.disconnect()); const tDropB = Date.now(); await sleep(5000);
  const t0b = Date.now(); await page.evaluate(() => window.liveSocket.connect());
  await page.waitForFunction(last => { const m = document.body.innerText.match(/T\d{13}/g) || []; return m.some(s => Number(s.slice(1)) > last); }, t0b, { timeout: 15000 });
  rb.reconnect_to_new_line_ms = Date.now() - t0b;
  const ts = (await text(page)).match(/T\d{13}/g).map(s => Number(s.slice(1))).filter(t => t > tDropB - 1000);
  rb.lines_written_during_drop_and_shown_after = ts.filter(t => t > tDropB && t < t0b).length;
  rb.largest_gap_between_lines_ms = Math.max(...ts.slice(1).map((t,i) => t - ts[i]));
  out.drop_b = rb; await page.close();
  await browser.close();
  fs.writeFileSync(process.env.OUT, JSON.stringify(out, null, 1)); console.log(JSON.stringify(out, null, 1));
})().catch(e => { console.error(e); process.exit(1); });
