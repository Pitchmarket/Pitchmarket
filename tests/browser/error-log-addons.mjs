// A script added by a browser add-on (e.g. Google Translate) that fails to
// load isn't reported; one of the site's own files failing still is.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const logged = [];
const { page, browser } = await openPage('http://127.0.0.1:8765/index.html', {
  routes: { teams: () => [], 'rpc/log_client_error': (req) => { logged.push(JSON.parse(req.postData() || '{}').p_message); return null; } },
});
try {
  await page.route(/translate\.google\.com/, (r) => r.abort());
  await page.waitForFunction(() => typeof sb !== 'undefined' && sb);
  await page.evaluate(() => {
    const add = (src) => { const s = document.createElement('script'); s.src = src; document.body.appendChild(s); };
    add('https://translate.google.com/translate_a/element.js?cb=x');   // an add-on's script
    add(location.origin + '/missing-file.js');                         // one of ours
  });
  await page.waitForTimeout(1500);
  assert.ok(!logged.some(m => /translate\.google/.test(m)), 'add-on failure not reported: ' + JSON.stringify(logged));
  assert.ok(logged.some(m => /missing-file\.js/.test(m)), 'own file failure reported: ' + JSON.stringify(logged));
  console.log('ok');
} finally { await browser.close(); }
