// Launch trim: empty ad spaces stay hidden for free players (and every ad
// for paid ones), and an asset-class card whose figures say "Soon" is left out.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const BASE = 'http://127.0.0.1:8765/index.html';
const noHelp = { 'pm-help': 'off' };
const shown = (page, id) => page.$eval('#' + id, (el) => getComputedStyle(el).display !== 'none');

// Nothing filled in admin: no ad boxes, and no "Soon" card.
let { page, errors, browser } = await openPage(BASE, { routes: { site_settings: () => [], teams: () => [] }, storage: noHelp, viewport: { width: 1600, height: 900 } });
try {
  await page.waitForFunction(() => document.querySelectorAll('#classesGrid .class-card').length > 0, null, { timeout: 8000 });
  await page.evaluate(() => applyProStatus(false));   // a free player
  for (const id of ['adTopBanner', 'adNativeBanner', 'adRailLeft', 'adRailRight'])
    assert.equal(await shown(page, id), false, id + ' hidden while empty');
  const titles = await page.locator('#classesGrid h3').allTextContents();
  assert.equal(titles.length, 2);
  assert.ok(!titles.some((t) => /bonds/i.test(t)), 'no "Soon" card');
  assert.deepEqual(errors, []);
} finally { await browser.close(); }

// An ad filled in admin shows for a free player and goes for a paid one.
const settings = [{ key: 'ad_top', value: { tag: 'Sponsored', copy: 'Boots half price', cta_text: 'Shop', cta_url: 'https://example.com' } }];
({ page, errors, browser } = await openPage(BASE, { routes: { site_settings: () => settings, teams: () => [] }, storage: noHelp }));
try {
  await page.waitForFunction(() => document.getElementById('adTopCopy').textContent === 'Boots half price', null, { timeout: 8000 });
  await page.evaluate(() => applyProStatus(false));
  assert.equal(await shown(page, 'adTopBanner'), true, 'filled ad shown to a free player');
  assert.equal(await shown(page, 'adNativeBanner'), false, 'the empty one still hidden');
  await page.evaluate(() => applyProStatus(true));
  assert.equal(await shown(page, 'adTopBanner'), false, 'no ads on a paid plan');
  assert.deepEqual(errors, []);
  console.log('ok');
} finally { await browser.close(); }
