// Renders a weekly email (Monday recap or Thursday preview) from a player's
// facts and moments: subject, HTML and plain text. No imports, no I/O.
// Every player-supplied string is escaped in the HTML.

const MAX_MOMENT_LINES = 5;

const LABEL = { recap: 'Monday recap', preview: 'Thursday preview' };

export function escapeHtml(value) {
  return String(value ?? '')
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

function ordinal(n) {
  const tens = n % 100;
  if (tens >= 11 && tens <= 13) return `${n}th`;
  return n + ({ 1: 'st', 2: 'nd', 3: 'rd' }[n % 10] || 'th');
}

const fixed1 = (n) => Number(n).toFixed(1);
const signed = (n) => (n > 0 ? '+' : '') + fixed1(n) + '%';
const coins = (n) => Number(n).toLocaleString('en-GB');

const ukTime = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/London', weekday: 'short', hour: 'numeric', minute: '2-digit', hour12: true,
});

// '3pm Sat', '3:30pm Sat' in UK time.
export function formatUkTime(iso) {
  const parts = Object.fromEntries(ukTime.formatToParts(new Date(iso)).map((p) => [p.type, p.value]));
  const minutes = parts.minute === '00' ? '' : `:${parts.minute}`;
  return `${Number(parts.hour)}${minutes}${String(parts.dayPeriod).toLowerCase()} ${parts.weekday}`;
}

// The subject's words for a moment, or null when that kind has none.
function subjectFor(m, kind) {
  switch (m.kind) {
    case 'potw': return `You were Player of the Week in ${m.league} 🏆`;
    case 'league_finish': return `You finished ${ordinal(m.rank)} of ${m.of} in ${m.league}`;
    case 'away': return "Here's what happened while you were away";
    case 'rival': return `${fixed1(m.gap)}% behind ${m.name} in ${m.league}`;
    case 'milestone': return `You passed ${coins(m.amount)} coins 🎉`;
    case 'big_mover': return `${m.team} ${m.pct < 0 ? 'down' : 'up'} ${fixed1(Math.abs(m.pct))}% this week`;
    case 'shaky': return `${m.team} down ${fixed1(Math.abs(m.pct))}% — keep or sell?`;
    case 'fixtures': return kind === 'recap' ? 'Your clubs this week' : 'Your clubs this weekend';
    default: return null;
  }
}

function subjectLine(moments, kind) {
  for (const m of moments) {
    const s = subjectFor(m, kind);
    if (s) return s.replace(/\s+/g, ' ').trim();
  }
  return kind === 'recap' ? 'Your PitchMarket week' : 'Your PitchMarket weekend';
}

const matchName = (g) => (g.home ? `${g.team} v ${g.opponent}` : `${g.opponent} v ${g.team}`);

// One moment as a short line. `t` wraps player text: escapeHtml for the
// HTML version, identity for the plain text.
function momentLine(m, kind, t) {
  switch (m.kind) {
    case 'potw': return `You were Player of the Week in ${t(m.league)}${m.pct == null ? '' : ` with ${signed(m.pct)}`}.`;
    case 'league_finish': return `You finished ${ordinal(m.rank)} of ${m.of} in ${t(m.league)}${m.pct == null ? '' : ` (${signed(m.pct)} this week)`}.`;
    case 'away': {
      const since = m.days == null ? "It's been a while since your last visit." : `It's been ${m.days} days since your last visit.`;
      return m.chg_pct == null ? since : `${since} Your shares are ${signed(m.chg_pct)} over the last 7 days.`;
    }
    case 'rival': return `You're ${fixed1(m.gap)}% behind ${t(m.name)} in ${t(m.league)}.`;
    case 'milestone': return `Your total value passed ${coins(m.amount)} coins.`;
    case 'big_mover': return `${t(m.team)} ${m.pct < 0 ? 'down' : 'up'} ${fixed1(Math.abs(m.pct))}% this week.`;
    case 'shaky': return `${t(m.team)} is down ${fixed1(Math.abs(m.pct))}% this week while you're near the top of ${t(m.league)}. Keep or sell?`;
    case 'fixtures': {
      const list = m.games.map((g) => `${t(matchName(g))}, ${formatUkTime(g.kickoff)}`).join('; ');
      return `Your clubs ${kind === 'recap' ? 'this week' : 'this weekend'}: ${list}.`;
    }
    case 'best_worst': return `Best this week: ${t(m.best.team)} ${signed(m.best.pct)}. Worst: ${t(m.worst.team)} ${signed(m.worst.pct)}.`;
    case 'achievements': return null; // drawn as the box, not a line
    case 'kickabout': return `You have ${m.left} Kickabout ${m.left === 1 ? 'win' : 'wins'} left to play for today.`;
    default: return null;
  }
}

// 'Trading on Chelsea locks at kickoff, 3pm Sat.' for each game; when the
// player holds both clubs in a match, both are named in one line.
function lockLines(moments, t) {
  const fixtures = moments.find((m) => m.kind === 'fixtures');
  if (!fixtures) return [];
  return fixtures.games.map((g) => {
    const teams = Array.isArray(g.teams) && g.teams.length ? [...g.teams].sort() : [g.team];
    return `Trading on ${teams.map(t).join(' and ')} locks at kickoff, ${formatUkTime(g.kickoff)}.`;
  });
}

function shareRows(facts) {
  return (facts?.holdings || []).map((h) => ({
    team: h.closed ? `${h.team} (closed)` : h.team,
    shares: String(h.shares),
    price: Number(h.price).toFixed(2),
    change: h.chg_week_pct == null ? '' : signed(h.chg_week_pct),
  }));
}

const plain = (s) => String(s ?? '');

// The achievements box's lines, from facts.achievements: null when there is
// nothing to show. `t` wraps player text like momentLine's.
function achievementLines(a, t) {
  if (!a || typeof a !== 'object') return null;
  const badges = Array.isArray(a.badges) ? a.badges : [];
  const lines = badges.map((b) => `🏅 ${t(b.title)} (+${coins(b.reward)})`);
  if (Number(a.weekly_done) > 0) lines.push(`Weekly challenges: ${Number(a.weekly_done)} of ${Number(a.weekly_of) || 0} done`);
  if (Number(a.coins) > 0) lines.push(`+${coins(a.coins)} coins from achievements this week`);
  return lines.length ? lines : null;
}

// ai: optional { subject, intro } (already checked by the caller): its
// subject replaces the template's and its intro is the first paragraph.
export function renderEmail({ kind, facts, moments, news, links, ai = null }) {
  const list = Array.isArray(moments) ? moments : [];
  const name = facts?.display_name || 'Trader';
  const aiSubject = typeof ai?.subject === 'string' ? ai.subject.replace(/\s+/g, ' ').trim() : '';
  const aiIntro = typeof ai?.intro === 'string' ? ai.intro.trim() : '';
  const subject = aiSubject || subjectLine(list, kind);
  const shown = list.filter((m) => m.kind !== 'achievements').slice(0, MAX_MOMENT_LINES);
  const lines = shown.map((m) => momentLine(m, kind, plain)).filter(Boolean);
  const heading = kind === 'recap' ? 'This week' : 'This weekend';
  const box = achievementLines(facts?.achievements, plain);
  const newsText = kind === 'recap' && typeof news === 'string' ? news.trim() : '';
  const reason = `You're getting this because you asked for the ${LABEL[kind] || LABEL.recap}`;
  const rows = shareRows(facts);

  // ---- Plain text ----
  // Sections, each a list of lines, joined by one blank line.
  const locksText = lockLines(list, plain);
  const text = [
    [`Hi ${name},`],
    aiIntro ? [aiIntro] : [],
    lines.length ? [heading, ...lines] : [],
    box ? ['Your achievements', ...box] : [],
    rows.length ? ['Your shares', ...rows.map((r) => `${r.team}: ${r.shares} shares at ${r.price}, ${r.change || '-'} this week`)] : [],
    locksText,
    newsText ? ['News', newsText] : [],
    [`Open PitchMarket: ${links.site}`],
    [`${reason}.`, `Unsubscribe: ${links.unsubscribe}`, `Email settings: ${links.settings}`],
  ].filter((section) => section.length).map((section) => section.join('\n')).join('\n\n');

  // ---- HTML ----
  const e = escapeHtml;
  const p = (inner, style = '') => `<p style="margin:0 0 12px;font-size:15px;line-height:1.5;color:#1a1f2b;${style}">${inner}</p>`;
  const cell = 'padding:6px 8px;border-bottom:1px solid #e3e6ec;font-size:14px;color:#1a1f2b;';
  const head = 'padding:6px 8px;border-bottom:2px solid #c9ced8;font-size:13px;color:#4a5263;text-align:left;';
  const table = rows.length ? `
<h2 style="margin:20px 0 8px;font-size:17px;color:#1a1f2b;">Your shares</h2>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;">
<tr><th style="${head}">Team</th><th style="${head}text-align:right;">Shares</th><th style="${head}text-align:right;">Price</th><th style="${head}text-align:right;">Week</th></tr>
${rows.map((r) => `<tr><td style="${cell}">${e(r.team)}</td><td style="${cell}text-align:right;">${e(r.shares)}</td><td style="${cell}text-align:right;">${e(r.price)}</td><td style="${cell}text-align:right;color:${r.change.startsWith('-') ? '#b42318' : '#067647'};">${e(r.change)}</td></tr>`).join('\n')}
</table>` : '';
  const locks = lockLines(list, e);
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light">
<meta name="supported-color-schemes" content="light">
<title>${e(subject)}</title>
</head>
<body style="margin:0;padding:0;background:#eef1f5;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" bgcolor="#eef1f5" style="background:#eef1f5;">
<tr><td align="center" style="padding:24px 12px;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" bgcolor="#ffffff" style="max-width:560px;background:#ffffff;border-radius:8px;font-family:Arial,Helvetica,sans-serif;">
<tr><td style="padding:24px;">
<div style="font-size:13px;font-weight:bold;letter-spacing:0.5px;color:#0b6e4f;margin:0 0 16px;">PITCHMARKET</div>
${p(`Hi ${e(name)},`)}
${aiIntro ? p(e(aiIntro)) : ''}
${lines.length ? `<h2 style="margin:20px 0 8px;font-size:17px;color:#1a1f2b;">${heading}</h2>\n${shown.map((m) => momentLine(m, kind, e)).filter(Boolean).map((line) => p(line)).join('\n')}` : ''}
${box ? `<div style="margin:20px 0 12px;padding:12px 16px;background:#f3f8f5;border:1px solid #cfe5da;border-radius:8px;">
<h2 style="margin:0 0 8px;font-size:17px;color:#1a1f2b;">Your achievements</h2>
${achievementLines(facts.achievements, e).map((line) => p(line, 'margin:0 0 6px;')).join('\n')}
</div>` : ''}
${table}
${locks.length ? `<div style="margin:16px 0 0;">${locks.map((l) => p(l, 'font-size:14px;margin:0 0 6px;')).join('\n')}</div>` : ''}
${newsText ? `<h2 style="margin:20px 0 8px;font-size:17px;color:#1a1f2b;">News</h2>\n${p(e(newsText).replace(/\r?\n/g, '<br>'))}` : ''}
<table role="presentation" cellpadding="0" cellspacing="0" style="margin:20px 0 8px;"><tr><td bgcolor="#0b6e4f" style="background:#0b6e4f;border-radius:6px;">
<a href="${e(links.site)}" style="display:inline-block;padding:12px 22px;font-size:15px;font-weight:bold;color:#ffffff;text-decoration:none;">Open PitchMarket</a>
</td></tr></table>
</td></tr>
<tr><td style="padding:16px 24px;border-top:1px solid #e3e6ec;font-size:12px;line-height:1.5;color:#4a5263;">
${reason}.<br>
<a href="${e(links.unsubscribe)}" style="color:#4a5263;">Unsubscribe</a> &middot; <a href="${e(links.settings)}" style="color:#4a5263;">Email settings</a>
</td></tr>
</table>
</td></tr>
</table>
</body>
</html>`;

  return { subject, html, text };
}
