// Switching Kickabout games while one is still loading: the late answer for
// the first game must not be drawn as the second game (it used to crash with
// "st.guesses is undefined" when the second game was Ball Knowledge).
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const state = (game) => ({ game, day: '2026-12-01', signed_in: false, finished: false, won: false, coins: 0, max_guesses: 10, guesses: [], rows: [], total_rows: 5 });
const routes = {
  teams: () => [],
  'rpc/kickabout_state': async (req) => {
    const game = JSON.parse(req.postData() || '{}').p_game;
    if (game === 'scouted') await new Promise(r => setTimeout(r, 2500));   // slow
    return state(game);
  },
};
const { page, errors, browser } = await openPage('http://127.0.0.1:8765/index.html', { routes });
try {
  await page.locator('.ka-tab[data-game="journeyman"]').click();
  await page.waitForFunction(() => typeof kaState !== 'undefined' && kaState && kaState.game === 'journeyman', null, { timeout: 8000 });
  await page.waitForTimeout(3500);   // the slow Scouted answer arrives meanwhile
  assert.equal(await page.evaluate(() => kaState.game), 'journeyman', 'Journeyman still showing');
  assert.equal(await page.evaluate(() => kaStates.scouted && kaStates.scouted.game), 'scouted', 'Scouted answer kept for later');
  assert.deepEqual(errors, []);
  console.log('ok');
} finally { await browser.close(); }
