// Front page in plain football words: default hero, no finance jargon, and
// "How it works" opens the help box.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const norm = (s) => s.replace(/\s+/g, ' ').trim();
const JARGON = /equity|equities|instrument|bonds|tenor|coupon|liquidity|volatility/i;

const { page, errors, browser } = await openPage(URL_, { storage: { 'pm-help': 'off' } });
try {
  await page.waitForSelector('#heroLine1');
  const hero = norm(await page.$eval('.hero-copy', (el) => el.textContent));
  assert.match(hero, /FREE FOOTBALL TRADING GAME/);
  assert.match(hero, /Back your clubs\.\s*Beat your mates\./);
  assert.ok(hero.includes('Buy shares in clubs with 2,000 free coins. Prices move after every real match — win, and your clubs go up. Top the table with your mates in a private league.'));
  assert.ok(hero.includes('Play free') && hero.includes('How it works'));
  assert.ok(hero.includes('Free coins to start') && hero.includes('Clubs to back') && hero.includes('Leagues with your mates'));
  assert.equal(await page.isVisible('#heroLine3'), false, 'blank line 3 is hidden');
  for (const sel of ['.hero', '#helpOverlay', '#classes']) {
    const t = await page.$eval(sel, (el) => el.textContent);
    assert.ok(!JARGON.test(t), sel + ' still has jargon: ' + (t.match(JARGON) || [])[0]);
  }
  const cls = norm(await page.$eval('#classes', (el) => el.textContent));
  assert.ok(cls.includes('Two ways to play') && cls.includes('Club shares') && cls.includes('Champions League runs'));
  assert.equal(await page.$eval('#heroBtn1', (a) => a.getAttribute('href')), '#explorer');
  // The leagues section header is plain too.
  const mk = norm(await page.$eval('#markets', (el) => el.textContent));
  assert.ok(!/Composites|MARKET INDICES|blended index/i.test(mk), '#markets still has old wording');
  assert.equal(norm(await page.$eval('#secMarketsEyebrow', (el) => el.textContent)), 'THE LEAGUES');
  assert.equal(norm(await page.$eval('#secMarketsTitle', (el) => el.textContent)), 'Pick a league');
  assert.equal(norm(await page.$eval('#secMarketsDesc', (el) => el.textContent)), 'Every competition in one place. See how its clubs are doing, then back the ones you rate.');

  // "How it works" is a real button: a click and the Space key both open help.
  assert.equal(await page.$eval('#heroBtn2', (b) => b.tagName + ':' + b.type + ':' + b.className), 'BUTTON:button:btn-ghost');
  assert.equal(await page.isVisible('#helpOverlay'), false);
  await page.click('#heroBtn2');
  await page.waitForSelector('#helpOverlay.open', { timeout: 5000 });
  assert.ok(norm(await page.$eval('#helpOverlay', (el) => el.textContent)).includes('More to explore'));
  await page.evaluate(() => document.getElementById('helpOverlay').classList.remove('open'));
  await page.focus('#heroBtn2');
  await page.keyboard.press('Space');
  await page.waitForSelector('#helpOverlay.open', { timeout: 5000 });
  assert.deepEqual(errors, [], 'page errors');
  console.log('ok - front page copy');
} catch (e) { console.log('not ok - front page copy'); throw e; } finally { await browser.close(); }
