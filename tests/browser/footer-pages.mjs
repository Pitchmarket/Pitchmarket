// The footer's About, Rules of trading, Risk disclosure and Privacy links open their
// pages (text from admin, escaped), straight links like /#rules open them on
// load, old saved footer links still work, and the bottom line links to the
// risk page.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const BASE = 'http://127.0.0.1:8765/index.html';
const settings = [
  { key: 'footer', value: { line: 'PITCHMARKET', links: [
    { label: 'About', href: '#classes' },               // saved before the pages existed
    { label: 'Rules of trading', href: '#rules' },
    { label: 'Risk disclosure', href: '#risk' },
    { label: 'Contact', href: 'mailto:support@pitchmarketgame.com' },
  ] } },
  { key: 'pages', value: {
    about: { title: 'About us', text: 'First para.\n\nSecond <b>bold</b> para. <img src=x onerror="window.__xss=1">' },
    rules: { title: 'The rules', text: 'Rules text.' },
    risk: { title: 'Risks', text: 'Risk text.' },
  } },
  { key: 'disclaimer', value: { text: 'Short line.' } },
];
const routes = { site_settings: () => settings, teams: () => [] };
const noHelp = { 'pm-help': 'off' };

let { page, errors, browser } = await openPage(BASE, { routes, storage: noHelp });
try {
  const open = () => page.locator('#infoOverlay.open');
  await page.waitForFunction(() => document.querySelectorAll('#footLinks a').length === 7, null, { timeout: 8000 });
  assert.equal(await page.locator('#footLinks a').first().getAttribute('href'), '#about', 'old #classes link is sent to the About page');

  await page.locator('#footLinks a', { hasText: 'About' }).click();
  await open().waitFor();
  assert.equal(await page.locator('#infoTitle').textContent(), 'About us');
  assert.equal(await page.locator('#infoBody p').count(), 2, 'blank line starts a new paragraph');
  assert.equal(await page.locator('#infoBody b').textContent(), 'bold');
  assert.equal(await page.evaluate(() => window.__xss), undefined, 'page text is sanitised');
  assert.ok(page.url().endsWith('#about'));

  await page.keyboard.press('Escape');
  await page.waitForFunction(() => !document.getElementById('infoOverlay').classList.contains('open'));
  assert.ok(!page.url().includes('#about'), 'closing clears the address');

  await page.locator('#disclaimerText a').click();
  await open().waitFor();
  assert.equal(await page.locator('#infoTitle').textContent(), 'Risks');
  assert.ok((await page.locator('#disclaimerText').textContent()).startsWith('Short line.'));
  await page.locator('#infoClose').click();

  assert.equal(await page.locator('#footLinks a', { hasText: 'Contact' }).getAttribute('href'), 'mailto:support@pitchmarketgame.com');
  // Saved footer and pages from before the Privacy, Terms and Refunds pages: the links are added
  // before Contact, and the built-in policy opens.
  const labels = await page.locator('#footLinks a').allTextContents();
  assert.deepEqual(labels, ['About', 'Rules of trading', 'Risk disclosure', 'Privacy', 'Terms', 'Refunds', 'Contact']);
  await page.locator('#footLinks a', { hasText: 'Privacy' }).click();
  await open().waitFor();
  assert.equal(await page.locator('#infoTitle').textContent(), 'Privacy policy');
  assert.match(await page.locator('#infoBody').textContent(), /13 or over/);
  await page.locator('#infoClose').click();
  for (const [label, title, re] of [['Terms', 'Terms of service', /governed by the law of the State of New York/], ['Refunds', 'Refund policy', /within 14 days of your first ever payment/]]) {
    await page.locator('#footLinks a', { hasText: label }).click();
    await open().waitFor();
    assert.equal(await page.locator('#infoTitle').textContent(), title);
    assert.match(await page.locator('#infoBody').textContent(), re);
    await page.locator('#infoClose').click();
  }
  assert.deepEqual(errors, []);
} finally { await browser.close(); }

// A direct link opens the page on load, on a phone, without the help box.
({ page, errors, browser } = await openPage(BASE + '#rules', { routes, viewport: { width: 390, height: 844 } }));
try {
  await page.locator('#infoOverlay.open').waitFor({ timeout: 8000 });
  await page.waitForFunction(() => document.getElementById('infoTitle').textContent === 'The rules', null, { timeout: 8000 });
  assert.equal(await page.locator('#helpOverlay.open').count(), 0, 'help box stays shut');
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  assert.ok(overflow <= 0, 'no sideways scroll on a phone');
  assert.deepEqual(errors, []);
  console.log('ok');
} finally { await browser.close(); }
