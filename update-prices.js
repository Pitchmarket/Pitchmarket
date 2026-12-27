// update-prices.js
//
// Run by GitHub Actions on a schedule. For every finished match in
// your covered leagues since the last run, asks an AI provider to
// weigh the result and writes a PROPOSED price move into the
// match_events table as status='pending' — nothing touches a real
// team price until you approve it in admin.html's Price Approvals tab
// (or until auto-apply handles it, if that's switched on).
//
// AI provider is modular: set AI_PROVIDER to 'gemini' (default, free)
// or 'claude' (paid, better judgment) — everything else about the
// pipeline stays exactly the same either way.
//
// Required environment variables (set as GitHub Secrets):
//   FOOTBALL_DATA_API_KEY     — from football-data.org
//   SUPABASE_URL              — same one already in your site's config
//   SUPABASE_SERVICE_ROLE_KEY — Settings -> API in Supabase.
//     NOT the anon key. Bypasses all security rules — must NEVER go
//     in pitchmarket.html, admin.html, or any file a browser can see.
//
// One of these two, depending on AI_PROVIDER:
//   GEMINI_API_KEY    — from aistudio.google.com (free, no card needed)
//   ANTHROPIC_API_KEY — from console.anthropic.com (paid, optional upgrade)
//
// Optional:
//   AI_PROVIDER   — 'gemini' (default) or 'claude'
//   GEMINI_MODEL  — defaults to 'gemini-3.6-flash'. Google renames these
//                   models fairly often — check aistudio.google.com if
//                   this one starts erroring, and update the secret/default
//                   without touching any other code.
//   AI_MIN_GAP_MS — minimum milliseconds between AI calls (default 4500,
//                   about 13 per minute). The free Gemini tier caps
//                   requests per minute; on a full matchday this script
//                   can have 40+ matches to price, and without pacing it
//                   walks straight into that cap and every remaining
//                   match fails. That is what happened on 10 Oct 2026.

import { createClient } from '@supabase/supabase-js';
import { NEXT_STAGE, stageFields, needsReview, legOf } from './ucl-stages.js';

const FOOTBALL_DATA_API_KEY = process.env.FOOTBALL_DATA_API_KEY;
const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_SERVICE_ROLE_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;
const AI_PROVIDER = (process.env.AI_PROVIDER || 'gemini').toLowerCase();
const GEMINI_API_KEY = process.env.GEMINI_API_KEY;
const GEMINI_MODEL = process.env.GEMINI_MODEL || 'gemini-3.6-flash';
const ANTHROPIC_API_KEY = process.env.ANTHROPIC_API_KEY;
// How many days back to check for finished matches. Default 3 is plenty
// for the hourly schedule. Raise it temporarily (e.g. LOOKBACK_DAYS=14)
// for a one-off catch-up run after fixing team name aliases.
const LOOKBACK_DAYS = parseInt(process.env.LOOKBACK_DAYS || '3', 10);

// Pacing and retries for the AI calls. These exist because the failure
// they prevent is silent and total: one rate-limit wall used to mark
// every remaining match of the day as skipped, with no reason recorded.
const AI_MIN_GAP_MS = parseInt(process.env.AI_MIN_GAP_MS || '4500', 10);
const AI_MAX_RETRIES = parseInt(process.env.AI_MAX_RETRIES || '4', 10);
// How many matches to price in a single AI request. One request per
// MATCHDAY instead of one per match: a 10-match Saturday costs one call,
// not ten, which is what keeps a real matchday inside the free tier's
// daily cap. Set to 1 to go back to one call per match.
const AI_BATCH_SIZE = Math.max(1, Math.min(25, parseInt(process.env.AI_BATCH_SIZE || '10', 10)));
// Output token ceiling per AI call. Only worth touching if the log says
// the model ran out of budget mid-answer.
const AI_MAX_OUTPUT = parseInt(process.env.AI_MAX_OUTPUT || '0', 10);
// If this many AI calls fail back to back, the provider is down or the
// daily quota is gone. Stop the run rather than writing dozens of
// skipped rows — unlogged matches get picked up on the next run.
const AI_FAIL_STREAK_ABORT = parseInt(process.env.AI_FAIL_STREAK_ABORT || '4', 10);

// Auto-apply: when on, routine price moves are applied straight away
// with no approval step. Anything larger than AUTO_APPLY_MAX_PCT is
// still held for review — those are the ones most likely to be a bad
// team match or a misread scoreline, and they are also the ones that
// would do the most damage to the leaderboard if wrong.
const AUTO_APPLY = (process.env.AUTO_APPLY || 'false').toLowerCase() === 'true';
const AUTO_APPLY_MAX_PCT = parseFloat(process.env.AUTO_APPLY_MAX_PCT || '8');

let supabase; // created inside main(), after the required-variable check below

// football-data.org competition code -> your `league` key in Supabase.
// Only the leagues this free data source actually covers.
export const COMPETITIONS = {
  PL:  'epl',
  PD:  'laliga',
  SA:  'seriea',
  BL1: 'bundesliga',
  FL1: 'ligue1',
  CL:  'championsleague',
  ELC: 'championship',   // English Championship
  PPL: 'portugal',       // Primeira Liga
  DED: 'eredivisie',     // Eredivisie
  BSA: 'brazil',         // Brasileirão Série A
};

// ============================================================
// Team name matching
//
// football-data.org team names -> the exact names stored in your
// teams table. Only names that DIFFER need an entry: fold() already
// strips accents, punctuation and FC/CF/AFC-style noise, so
// "Middlesbrough FC" matches "Middlesbrough" with no alias at all.
//
// Any name that can't be resolved is printed in the run summary at the
// end of the log, grouped by league and already formatted as alias
// lines, so adding a missing club is copy-and-paste rather than
// detective work.
// ============================================================
const NAME_ALIASES = {
  // Premier League
  'Manchester City FC': 'Manchester City', 'Arsenal FC': 'Arsenal', 'Liverpool FC': 'Liverpool',
  'Manchester United FC': 'Manchester United', 'Chelsea FC': 'Chelsea', 'Tottenham Hotspur FC': 'Tottenham Hotspur',
  'Newcastle United FC': 'Newcastle United', 'Aston Villa FC': 'Aston Villa',
  'Brighton & Hove Albion FC': 'Brighton', 'Nottingham Forest FC': 'Nottm Forest',
  'Crystal Palace FC': 'Crystal Palace', 'Wolverhampton Wanderers FC': 'Wolves',
  'Ipswich Town FC': 'Ipswich Town', 'Hull City AFC': 'Hull', 'Coventry City FC': 'Coventry',
  'Leeds United FC': 'Leeds', 'Sunderland AFC': 'Sunderland', 'Everton FC': 'Everton',
  'Brentford FC': 'Brentford', 'Fulham FC': 'Fulham', 'AFC Bournemouth': 'Bournemouth',
  // La Liga
  'Real Madrid CF': 'Real Madrid', 'FC Barcelona': 'Barcelona', 'Club Atlético de Madrid': 'Atlético Madrid',
  'Athletic Club': 'Athletic Bilbao', 'Real Sociedad de Fútbol': 'Real Sociedad', 'Villarreal CF': 'Villarreal',
  'Real Betis Balompié': 'Betis', 'Sevilla FC': 'Sevilla', 'Valencia CF': 'Valencia',
  'RC Celta de Vigo': 'Celta', 'Rayo Vallecano de Madrid': 'Rayo Vallecano', 'Getafe CF': 'Getafe',
  'RCD Espanyol de Barcelona': 'Espanyol', 'Deportivo Alavés': 'Alavés', 'Levante UD': 'Levante',
  'CA Osasuna': 'Osasuna', 'Elche CF': 'Elche', 'RC Deportivo de La Coruña': 'Deportivo',
  'Real Racing Club': 'Racing Santander', 'Real Racing Club de Santander': 'Racing Santander', 'Málaga CF': 'Málaga',
  // Serie A
  'FC Internazionale Milano': 'Inter Milan', 'AC Milan': 'AC Milan', 'Juventus FC': 'Juventus',
  'SSC Napoli': 'Napoli', 'AS Roma': 'AS Roma', 'Atalanta BC': 'Atalanta',
  'SS Lazio': 'Lazio', 'ACF Fiorentina': 'Fiorentina', 'Bologna FC 1909': 'Bologna',
  'Torino FC': 'Torino', 'Udinese Calcio': 'Udinese', 'Genoa CFC': 'Genoa',
  'US Sassuolo Calcio': 'Sassuolo', 'Cagliari Calcio': 'Cagliari', 'Parma Calcio 1913': 'Parma 1913',
  'US Lecce': 'Lecce', 'AC Monza': 'Monza', 'Como 1907': 'Como',
  'Venezia FC': 'Venezia', 'Frosinone Calcio': 'Frosinone',
  // Bundesliga
  'FC Bayern München': 'Bayern Munich', 'Borussia Dortmund': 'Borussia Dortmund', 'Bayer 04 Leverkusen': 'Bayer Leverkusen',
  'RB Leipzig': 'RB Leipzig', 'Eintracht Frankfurt': 'Eintracht Frankfurt', 'VfB Stuttgart': 'VfB Stuttgart',
  'TSG 1899 Hoffenheim': 'Hoffenheim', 'Sport-Club Freiburg': 'Freiburg',
  'Borussia Mönchengladbach': 'Mönchengladbach', 'SV Werder Bremen': 'Werder',
  '1. FC Union Berlin': 'Union Berlin', '1. FSV Mainz 05': 'Mainz', 'FC Augsburg': 'Augsburg',
  'Hamburger SV': 'Hamburg', '1. FC Köln': 'Köln', 'FC Schalke 04': 'Schalke',
  'SC Paderborn 07': 'Paderborn', 'SV 07 Elversberg': 'SV Elversberg',
  // Ligue 1
  'Paris Saint-Germain FC': 'Paris Saint-Germain', 'Olympique de Marseille': 'Marseille', 'AS Monaco FC': 'Monaco',
  'Olympique Lyonnais': 'Lyon', 'LOSC Lille': 'Lille', 'OGC Nice': 'Nice',
  'Racing Club de Lens': 'Lens', 'Stade Rennais FC 1901': 'Stade Rennes FC 1901',
  'Racing Club de Strasbourg Alsace': 'Strasbourg', 'Toulouse FC': 'Toulouse',
  'Paris FC': 'Paris FC', 'FC Lorient': 'Lorient', 'Stade Brestois 29': 'Brest',
  'Angers SCO': 'Angers', 'Le Havre AC': 'Le Havre', 'AJ Auxerre': 'Auxerre',
  'ES Troyes AC': 'Troyes', 'Le Mans FC': 'Le Mans',
  // Championship
  'West Ham United FC': 'West Ham', 'Middlesbrough FC': 'Middlesbrough',
  'Southampton FC': 'Southampton', 'Norwich City FC': 'Norwich City',
  'Burnley FC': 'Burnley', 'Millwall FC': 'Millwall', 'Sheffield United FC': 'Sheffield United',
  'Derby County FC': 'Derby County', 'Bristol City FC': 'Bristol City', 'Wrexham AFC': 'Wrexham',
  'Queens Park Rangers FC': 'QPR', 'Swansea City AFC': 'Swansea',
  'Birmingham City FC': 'Birmingham', 'West Bromwich Albion FC': 'West Bromwich Albion',
  'Watford FC': 'Watford', 'Portsmouth FC': 'Portsmouth', 'Cardiff City FC': 'Cardiff City',
  'Blackburn Rovers FC': 'Blackburn Rovers', 'Stoke City FC': 'Stoke City',
  'Preston North End FC': 'Preston', 'Bolton Wanderers FC': 'Bolton',
  'Charlton Athletic FC': 'Charlton', 'Lincoln City FC': 'Lincoln City',

  // ---------- Primeira Liga (full roster) ----------
  'Sport Lisboa e Benfica': 'Benfica', 'SL Benfica': 'Benfica',
  'FC Porto': 'FC Porto', 'Futebol Clube do Porto': 'FC Porto',
  'Sporting Clube de Portugal': 'Sporting CP', 'Sporting CP': 'Sporting CP',
  'Sporting Clube de Braga': 'Sporting Braga', 'SC Braga': 'Sporting Braga',
  'Vitória Sport Clube': 'Vitória SC', 'Vitória SC': 'Vitória SC', 'Vitória Guimarães': 'Vitória SC',
  'FC Famalicão': 'Famalicão', 'Futebol Clube de Famalicão': 'Famalicão',
  'CD Santa Clara': 'Santa Clara', 'Santa Clara': 'Santa Clara',
  'Gil Vicente FC': 'Gil Vicente',
  'FC Arouca': 'Arouca',
  'Académico de Viseu FC': 'Académico de Viseu', 'Académico Viseu': 'Académico de Viseu',
  'GD Estoril Praia': 'Estoril', 'Estoril Praia': 'Estoril',
  'FC Alverca': 'Alverca', 'Alverca': 'Alverca',
  'Moreirense FC': 'Moreirense',
  'CD Nacional': 'Nacional', 'Nacional': 'Nacional',
  'CS Marítimo': 'Marítimo', 'Marítimo': 'Marítimo',
  'Rio Ave FC': 'Rio Ave',
  'CF Estrela da Amadora': 'Estrela Amadora', 'Estrela da Amadora': 'Estrela Amadora',
  'Casa Pia AC': 'Casa Pia',

  // ---------- Eredivisie (full roster) ----------
  'AFC Ajax': 'Ajax', 'Ajax Amsterdam': 'Ajax',
  'PSV': 'PSV Eindhoven', 'PSV Eindhoven': 'PSV Eindhoven',
  'Feyenoord Rotterdam': 'Feyenoord',
  'AZ': 'AZ Alkmaar', 'AZ Alkmaar': 'AZ Alkmaar',
  "FC Twente '65": 'FC Twente', 'FC Twente': 'FC Twente',
  'FC Utrecht': 'FC Utrecht',
  'FC Groningen': 'Groningen',
  'SC Heerenveen': 'Heerenveen',
  'NEC': 'NEC', 'N.E.C.': 'NEC', 'NEC Nijmegen': 'NEC',
  'Go Ahead Eagles': 'Go Ahead Eagles',
  'Fortuna Sittard': 'Fortuna Sittard',
  'SBV Excelsior': 'Excelsior', 'Excelsior Rotterdam': 'Excelsior',
  'Sparta Rotterdam': 'Sparta Rotterdam',
  'SC Telstar': 'Telstar', 'Telstar': 'Telstar', 'Telstar 1963': 'Telstar',
  'SC Cambuur-Leeuwarden': 'Cambuur', 'SC Cambuur': 'Cambuur',
  'PEC Zwolle': 'PEC Zwolle',
  'ADO Den Haag': 'Den Haag',
  'Willem II Tilburg': 'Willem II', 'Willem II': 'Willem II',

  // ---------- Brazil Série A ----------
  'CR Flamengo': 'Flamengo', 'SE Palmeiras': 'Palmeiras', 'São Paulo FC': 'São Paulo',
  'SC Corinthians Paulista': 'Corinthians', 'Fluminense FC': 'Fluminense',
  'Grêmio FBPA': 'Grêmio', 'CA Mineiro': 'Atlético Mineiro', 'Clube Atlético Mineiro': 'Atlético Mineiro',
  'CA Paranaense': 'Athletico-PR', 'Club Athletico Paranaense': 'Athletico-PR',
  'Cruzeiro EC': 'Cruzeiro', 'EC Bahia': 'Bahia', 'RB Bragantino': 'Bragantino',
  'Coritiba FBC': 'Coritiba', 'Botafogo FR': 'Botafogo', 'EC Vitória': 'Vitória',
  'Santos FC': 'Santos', 'SC Internacional': 'Internacional', 'Mirassol FC': 'Mirassol',
  'Clube do Remo': 'Remo', 'CR Vasco da Gama': 'Vasco', 'Associação Chapecoense de Futebol': 'Chapecoense',
  'Chapecoense AF': 'Chapecoense',
};

// The Champions League needs its OWN table, because your UCL rows use
// short names ("Man City (UCL)", "Dortmund (UCL)", "Atlético (UCL)")
// while the domestic rows use long ones ("Manchester City", "Borussia
// Dortmund", "Atlético Madrid"). One shared table can only point each
// feed name at one of the two, so every UCL club whose short name
// differs from its domestic one would silently fail to match.
//
// Values here are the site name WITHOUT the " (UCL)" suffix, since
// findTeamRow strips that before comparing.
const UCL_ALIASES = {
  'Arsenal FC': 'Arsenal',
  'Manchester City FC': 'Man City',
  'FC Bayern München': 'Bayern',
  'Liverpool FC': 'Liverpool',
  'FC Barcelona': 'Barcelona',
  'Real Madrid CF': 'Real Madrid',
  'Aston Villa FC': 'Aston Villa',
  'Paris Saint-Germain FC': 'PSG',
  'Manchester United FC': 'Man Utd',
  'Borussia Dortmund': 'Dortmund',
  'FC Internazionale Milano': 'Inter',
  'VfB Stuttgart': 'VfB Stuttgart',
  'Sporting Clube de Portugal': 'SCP',
  'Como 1907': 'Como',
  'Real Betis Balompié': 'Betis',
  'AS Roma': 'Roma',
  'Racing Club de Lens': 'Lens',
  'FC Porto': 'Porto',
  'AEK Athens FC': 'AEK', 'AEK Athens': 'AEK',
  'Club Atlético de Madrid': 'Atlético',
  'FK Bodø/Glimt': 'Bodø/Glimt',
  'PSV': 'PSV',
  'Fenerbahçe SK': 'Fenerbahçe',
  'Club Brugge KV': 'Club Brugge',
  'SSC Napoli': 'Napoli',
  'RB Leipzig': 'RB Leipzig',
  'Villarreal CF': 'Villarreal',
  'FC Shakhtar Donetsk': 'Shakhtar Donetsk', 'Shakhtar Donetsk': 'Shakhtar Donetsk',
  'Viking FK': 'Viking',
  'LOSC Lille': 'LOSC',
  'Feyenoord Rotterdam': 'Feyenoord',
  'Galatasaray SK': 'Galatasaray',
  'SK Slavia Praha': 'Slavia Praha',
  'LASK': 'LASK', 'LASK Linz': 'LASK',
  'Sabah FK': 'Sabah',
  'ŠK Slovan Bratislava': 'Slovan Bratislava', 'SK Slovan Bratislava': 'Slovan Bratislava',
};

// Letters that don't decompose under NFD and so need spelling out.
const LETTER_FIXES = { 'ø':'o', 'æ':'ae', 'œ':'oe', 'ß':'ss', 'ð':'d', 'đ':'d', 'ł':'l', 'þ':'th', 'ı':'i' };

// Reduce a club name to a comparable core: accents folded, punctuation
// dropped, generic club-type noise removed. Applied to BOTH sides of
// every comparison, so it can only make matching more forgiving —
// "Famalicão"/"Famalicao", "N.E.C."/"NEC", "Bodø/Glimt"/"Bodo Glimt"
// all collapse to the same string.
export function fold(name){
  return String(name)
    .normalize('NFD').replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/[øæœßðđłþı]/g, c => LETTER_FIXES[c] || c)
    .replace(/[^a-z0-9 ]+/g, '')
    .replace(/\b(fc|cf|afc|cfc|sad)\b/g, '')
    .replace(/\s+/g, ' ')
    .trim();
}

// Every name this feed name could be stored as on the site, most
// specific first.
//
// This is deliberately a LIST, not a single translation. An alias used to
// replace the feed name outright, which meant an alias pointing at a name
// you don't use would break a match that the feed's own name would have
// made on its own: "Stade Brestois 29" was aliased to "Brest", so a row
// literally called "Stade Brestois 29" stopped matching. Aliases are now
// additive — they can only ever add a way to match, never remove one.
export function candidateKeys(name, isUCL){
  const out = [];
  const push = (v) => { const f = fold(v); if(f && !out.includes(f)) out.push(f); };
  if(isUCL && UCL_ALIASES[name]) push(UCL_ALIASES[name]);
  if(NAME_ALIASES[name]) push(NAME_ALIASES[name]);
  push(name);                      // the feed's own name, unchanged
  return out;
}

// football-data's free tier allows 10 requests a minute, and this script
// now makes two calls per competition instead of one. Retry a 429 rather
// than losing a whole league's matchday to a rate limit.
async function footballData(path, label){
  const url = `https://api.football-data.org/v4/${path}`;
  for(let attempt = 0; attempt < 4; attempt++){
    const res = await fetch(url, { headers: { 'X-Auth-Token': FOOTBALL_DATA_API_KEY } });
    if(res.ok) return res.json();
    if(res.status === 429 && attempt < 3){
      const wait = 15000 * (attempt + 1);
      console.log(`  football-data rate limit on ${label} — waiting ${wait / 1000}s.`);
      await sleep(wait);
      continue;
    }
    console.error(`football-data.org error for ${label}:`, res.status, (await res.text()).slice(0, 300));
    return null;
  }
  return null;
}

// Returns an array of matches, or null if the feed itself errored —
// which is a different thing from "no matches played", and shouldn't
// be treated as a quiet day.
async function fetchFinishedMatches(code, dateFrom, dateTo){
  const data = await footballData(
    `competitions/${code}/matches?status=FINISHED&dateFrom=${dateFrom}&dateTo=${dateTo}`,
    `${code} matches`
  );
  if(!data) return null;
  return data.matches || [];
}

// The current league table, which is the context the AI was missing. Without
// it, "Liverpool 2-0 Brighton" is just a 2-0 — the model can't tell whether
// Brighton are second or bottom, so every win looks equally routine.
//
// One request per competition, and only for competitions that actually have
// matches to price, so a quiet league costs nothing. Returns a Map keyed by
// the folded team name, or null if standings aren't available (some cup
// formats have none, which is survivable — the run just loses this context).
//
// Cached per fetcher, so the run (always footballData) asks once per
// competition, and a test's fake feed gets a cache of its own.
const standingsCaches = new WeakMap();
async function fetchStandings(code, fetchJson = footballData){
  if(!standingsCaches.has(fetchJson)) standingsCaches.set(fetchJson, new Map());
  const standingsCache = standingsCaches.get(fetchJson);
  if(standingsCache.has(code)) return standingsCache.get(code);
  const data = await fetchJson(`competitions/${code}/standings`, `${code} standings`);
  if(!data || !Array.isArray(data.standings)){
    standingsCache.set(code, null);
    return null;
  }

  const table = new Map();
  for(const group of data.standings){
    // TOTAL is the combined home+away table; HOME and AWAY are splits of it.
    if(group.type && group.type !== 'TOTAL') continue;
    for(const row of (group.table || [])){
      const name = row.team?.name;
      if(!name) continue;
      table.set(fold(name), {
        name,
        position: row.position,
        played: row.playedGames,
        points: row.points,
        goalDifference: row.goalDifference,
        // football-data sends form as "W,W,D,L,W" when it has it.
        form: typeof row.form === 'string' ? row.form.replace(/,/g, '') : '',
        groupName: group.group || '',
      });
    }
  }
  standingsCache.set(code, table.size ? table : null);
  return standingsCache.get(code);
}

// What the AI is told about one side of a match: where they sit and what
// they're currently worth on the site. Both matter — the table says how good
// they are, the price says how much of that is already priced in.
function describeSide(teamName, standing, teamRow){
  const bits = [];
  if(standing){
    bits.push(`${standing.position}${ordinalSuffix(standing.position)}`);
    bits.push(`${standing.points}pts`);
    if(standing.form) bits.push(`form ${standing.form}`);
  }
  if(teamRow) bits.push(`price ${Number(teamRow.price).toFixed(2)}`);
  return bits.length ? `${teamName} (${bits.join(', ')})` : teamName;
}

// The table as compact text, one club per line, with the site's own price
// beside each. The price column is what lets the model see that a club is
// already expensive for its position, or cheap for it.
function buildTableRows(standings, teams, isUCL){
  const rows = [...standings.values()].sort((a, b) => (a.position || 99) - (b.position || 99));
  return rows.slice(0, 40).map(r => {
    const row = teams ? findTeamRow(teams, r.name, isUCL) : null;
    const price = row ? Number(row.price).toFixed(2) : '—';
    const gd = r.goalDifference > 0 ? `+${r.goalDifference}` : `${r.goalDifference}`;
    return `  ${String(r.position).padStart(2)}. ${r.name.padEnd(28).slice(0, 28)}` +
           ` ${String(r.played).padStart(2)}pl ${String(r.points).padStart(2)}pts ` +
           `GD ${gd.padStart(3)}  ${(r.form || '').padEnd(5)}  price ${price}`;
  });
}

// ============================================================
// Champions League stages
//
// What ucl-stages.js needs to work out who goes out and who goes through:
// every match of the stage (all statuses, not just finished ones: the
// first leg of a tie, and whether the whole final league matchday has
// been played, both depend on matches that may not be finished yet), the
// league-phase list and the league-phase table. Each list is fetched at
// most once per run. A list the feed couldn't send comes back as null.
// ============================================================
const clStageCaches = new WeakMap();
function clStageList(fetchJson, stage){
  if(!clStageCaches.has(fetchJson)) clStageCaches.set(fetchJson, new Map());
  const cache = clStageCaches.get(fetchJson);
  if(!cache.has(stage)){
    // A thrown failure (network down) takes the same null path as an HTTP
    // error, so a cached rejection can never stop the run later on.
    cache.set(stage, Promise.resolve()
      .then(() => fetchJson(`competitions/CL/matches?stage=${stage}`, `CL ${stage} matches`))
      .then(data => (data ? data.matches || [] : null))
      .catch(err => {
        console.error(`  Could not fetch the CL ${stage} matches:`, err && err.message ? err.message : err);
        return null;
      }));
  }
  return cache.get(stage);
}

export async function clStageContext(fetchJson, stage){
  if(stage === 'LEAGUE_STAGE'){
    const leagueMatches = await clStageList(fetchJson, 'LEAGUE_STAGE');
    let standings = null;
    try{ standings = await fetchStandings('CL', fetchJson); }
    catch(err){ console.error('  Could not fetch the CL standings:', err && err.message ? err.message : err); }
    const table = standings ? { get: name => standings.get(fold(name)) } : null;
    return { stageMatches: [], leagueMatches, table };
  }
  return { stageMatches: await clStageList(fetchJson, stage), leagueMatches: [], table: null };
}

// A side gets priced only if it's on the site and not closed (knocked
// out, refunded, or the competition is over).
export function sideIsOpen(row){
  return !!(row && !row.closed);
}

const isStageMatch = (match) => match.stage === 'LEAGUE_STAGE' || !!NEXT_STAGE[match.stage];

// A Champions League stage match whose stage result couldn't be worked
// out (the note says why) is saved as a normal match but never applied on
// its own: a club that really went out must not reopen for trading before
// the admin has looked. An earlier league matchday or a first leg has no
// note, so it is priced as usual.
export function holdForStageNote(code, match, note){
  return code === 'CL' && !!match && isStageMatch(match) && !!note;
}

function ordinalSuffix(n){
  if(n % 100 >= 11 && n % 100 <= 13) return 'th';
  if(n % 10 === 1) return 'st';
  if(n % 10 === 2) return 'nd';
  if(n % 10 === 3) return 'rd';
  return 'th';
}

// ============================================================
// Modular AI provider layer.
//
// Prices a BATCH of matches in one request — one call per matchday
// rather than one per match. A 10-match Saturday used to cost 10
// requests; it now costs 1, which is what keeps a real matchday inside
// the free tier's daily cap instead of blowing through it.
//
// Both providers return the same shape:
//   { moves: Map(index -> { home, away, reason }) }  on success
//   { error: '<why>' }                              on failure
// The Map is keyed by each match's position in the batch, so a reply
// that covers only some of them is still usable — the missing ones get
// retried rather than the whole batch being thrown away. Swapping
// AI_PROVIDER never touches anything else.
// ============================================================
function buildBatchPrompt(items){
  const lines = items.map((it, i) =>
    `${i + 1}. ${describeSide(it.homeName, it.homeStanding, it.homeRow)} ${it.homeScore} - ${it.awayScore} ${describeSide(it.awayName, it.awayStanding, it.awayRow)}`
  ).join('\n');

  // Every match in a batch comes from one competition, so the table is
  // included once rather than per match.
  const competition = items[0] ? items[0].competitionName : '';
  const table = items[0] && items[0].tableRows && items[0].tableRows.length
    ? `\nCurrent ${competition} table:\n` + items[0].tableRows.join('\n') + '\n'
    : '';

  return `These ${items.length} ${competition} match${items.length === 1 ? '' : 'es'} have just finished. For EACH one, decide how much each team's stock price should move as a percentage.

These are tradeable stocks in a game, so a price should move by how much the result CHANGES what a club looks worth — not simply by who won.
${table}
How to size each move:
- What matters is whether the result was expected, not the scoreline on its own. Use the table positions, the form and the current prices above to judge that.
- Beating a side ABOVE you in the table, or priced higher than you, is a genuine statement: 4-8% for a convincing win, up to 12-15% for a thrashing or a real shock.
- Beating a side far BELOW you is expected and should barely move: 1-3%, even on a big scoreline. A 4-0 over a relegation side tells us nothing new.
- Losing to a side below you, or priced below you, is worse than losing to the leaders: 4-9% down. Losing to a title rival is mildly bad, not catastrophic: 2-4%.
- Draws are usually under 2%, but weight them by expectation too — a draw away at a far stronger side is a small positive for the underdog and a small negative for the favourite.
- Margin amplifies a move, it doesn't decide it. Judge the opponent first, the scoreline second.
- Form matters: a win that ends a bad run, or a loss that extends one, should move further than the same result mid-season from a steady side.
- The two sides are NOT mirror images. The winner gaining 6% does not mean the loser drops 6%.

Matches:
${lines}

Respond with ONLY a JSON array, one object per match, covering all ${items.length}, nothing else, no markdown fences:
[{"match": <the number above>, "home_delta_pct": <number, can be negative>, "away_delta_pct": <number, can be negative>, "reason": "<one short sentence naming why the result was or wasn't expected>"}]`;
}

// Pull the JSON array out of a reply and key it by match number. Tolerant
// on purpose: fenced code, a wrapper object, or prose either side of the
// array are all survivable, and an entry missing its "match" number falls
// back to its position. Anything the model omits simply isn't in the Map.
function parseBatchResponse(text, expectedCount){
  const cleaned = text.replace(/```json|```/g, '').trim();
  let parsed;
  try{
    parsed = JSON.parse(cleaned);
  } catch(e){
    const span = cleaned.match(/\[[\s\S]*\]/);
    let ok = false;
    if(span){
      try{ parsed = JSON.parse(span[0]); ok = true; } catch(e2){ /* fall through */ }
    }
    if(!ok){
      // Last resort: a reply cut off mid-array still has whole objects in
      // it. Salvage those rather than discarding a batch of good answers
      // because the final entry was clipped.
      const objects = cleaned.match(/\{[^{}]*\}/g) || [];
      const salvaged = [];
      for(const o of objects){
        try{ salvaged.push(JSON.parse(o)); } catch(e3){ /* skip that one */ }
      }
      if(salvaged.length === 0){
        console.error('  Could not parse AI response:', cleaned.slice(0, 400));
        return { error: 'the AI returned something that was not valid JSON' };
      }
      console.log(`  AI reply was malformed — salvaged ${salvaged.length} complete entr${salvaged.length === 1 ? 'y' : 'ies'} from it.`);
      parsed = salvaged;
    }
  }

  // Accept a bare array, or an object with the array under some key.
  let rows = Array.isArray(parsed) ? parsed : null;
  if(!rows && parsed && typeof parsed === 'object'){
    rows = Object.values(parsed).find(v => Array.isArray(v)) || null;
    // A single-match batch may legitimately come back as one object.
    if(!rows && ('home_delta_pct' in parsed)) rows = [parsed];
  }
  if(!rows) return { error: 'the AI reply contained no list of price moves' };

  const clamp = (n) => Math.max(-20, Math.min(20, Number(n) || 0));
  const moves = new Map();
  rows.forEach((row, position) => {
    if(!row || typeof row !== 'object') return;
    const num = Number(row.match);
    // "match" is 1-based in the prompt; fall back to list position.
    const idx = Number.isFinite(num) ? num - 1 : position;
    if(idx < 0 || idx >= expectedCount) return;
    if(row.home_delta_pct == null && row.away_delta_pct == null) return;
    moves.set(idx, {
      home: clamp(row.home_delta_pct),
      away: clamp(row.away_delta_pct),
      reason: typeof row.reason === 'string' ? row.reason : '',
    });
  });

  if(moves.size === 0) return { error: 'the AI reply had no usable price moves in it' };
  return { moves };
}

const sleep = (ms) => new Promise(r => setTimeout(r, ms));
let lastAICallAt = 0;

// Hold a minimum gap between AI calls. This is what stops a busy
// matchday from walking into the free tier's per-minute cap.
async function paceAICall(){
  const wait = AI_MIN_GAP_MS - (Date.now() - lastAICallAt);
  if(wait > 0) await sleep(wait);
  lastAICallAt = Date.now();
}

// 429 = rate limited, 5xx = provider wobble, 408 = timeout. All worth
// retrying. A 400 or 403 is a configuration problem and retrying it
// just burns the clock.
function isRetryable(status){ return status === 429 || status === 408 || (status >= 500 && status < 600); }

// Transient: the provider's problem, not your data's. Nothing about the
// match is wrong, so these must NOT leave a skipped row behind — the
// match is simply left unlogged for the next run to pick up. A 503 on
// Google's side filling your approvals queue with twenty permanent-looking
// failures is noise, not information.
function isTransient(status){ return status === 429 || status === 408 || (status >= 500 && status < 600); }

// How long to wait before retrying a provider wobble. Longer than the old
// backoff, because an overloaded Gemini commonly stays overloaded for a
// few minutes, and jittered so repeated runs don't retry in lockstep.
function backoffMs(attempt, status, hintedSeconds){
  if(hintedSeconds) return (hintedSeconds + 1) * 1000;
  const base = (status >= 500 && status < 600) ? 8000 : 5000;
  const grown = Math.min(60000, base * Math.pow(2, attempt));
  return Math.round(grown * (0.75 + Math.random() * 0.5));
}

// Errors there is no point carrying on through. A 429 that survived every
// retry means the quota is gone for now; 401/403 means the key is wrong;
// 400/404 means the model name is wrong. None of those will fix
// themselves in the next few seconds, and because one batch now covers
// ten matches, waiting for a streak of four would abandon forty of them.
function isFatal(status){
  return status === 429 || status === 401 || status === 403 || status === 400 || status === 404;
}
function fatalHint(status){
  if(status === 429) return 'rate limit or daily quota exhausted — this resets on its own';
  if(status === 401 || status === 403) return 'the API key was rejected';
  if(status === 400 || status === 404) return 'the request or model name was rejected';
  return '';
}

// Two request shapes. "strict" asks Gemini to emit JSON directly and to
// skip its reasoning pass — the current Flash models are thinking models,
// and thinking both costs output tokens and puts prose in the reply.
// "plain" is the fallback for any model or endpoint that rejects those
// options, so an unsupported setting can never take the whole run down.
function geminiBody(items, strict){
  const generationConfig = {
    // Generous: thinking tokens, when enabled, are drawn from this same
    // budget, so a tight limit gets spent before the answer even starts.
    maxOutputTokens: AI_MAX_OUTPUT || (1500 + items.length * 220),
    temperature: 0.4,
  };
  if(strict){
    generationConfig.responseMimeType = 'application/json';
    generationConfig.thinkingConfig = { thinkingBudget: 0 };
  }
  return JSON.stringify({
    contents: [{ parts: [{ text: buildBatchPrompt(items) }] }],
    generationConfig,
  });
}

// A thinking model returns several parts, and the reasoning trace can come
// FIRST. Reading parts[0] therefore grabs the thinking, not the answer —
// which is exactly how valid replies ended up reported as invalid JSON.
// Take every non-thought part; fall back to all parts if that's empty.
function extractGeminiText(data){
  const candidate = data.candidates?.[0];
  const parts = candidate?.content?.parts || [];
  const textOf = (list) => list.filter(p => typeof p?.text === 'string').map(p => p.text).join('');
  const answer = textOf(parts.filter(p => !p?.thought));
  return {
    text: (answer || textOf(parts)).trim(),
    finishReason: candidate?.finishReason || '',
    partCount: parts.length,
  };
}

async function askGemini(items){
  const url = `https://generativelanguage.googleapis.com/v1beta/models/${GEMINI_MODEL}:generateContent`;
  let strict = true;
  let body = geminiBody(items, strict);

  for(let attempt = 0; attempt <= AI_MAX_RETRIES; attempt++){
    await paceAICall();
    let res;
    try{
      res = await fetch(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'x-goog-api-key': GEMINI_API_KEY },
        body,
      });
    } catch(e){
      if(attempt < AI_MAX_RETRIES){ await sleep(backoffMs(attempt, 0)); continue; }
      return { error: `network error reaching Gemini: ${e.message}`, transient: true };
    }

    if(res.ok){
      const data = await res.json();
      const { text, finishReason, partCount } = extractGeminiText(data);

      if(!text){
        if(finishReason === 'MAX_TOKENS'){
          return { error: 'Gemini used its whole token budget before answering (raise AI_MAX_OUTPUT or lower AI_BATCH_SIZE)' };
        }
        return { error: `Gemini returned an empty response${finishReason ? ' (finishReason: ' + finishReason + ')' : ''}` };
      }

      const parsed = parseBatchResponse(text, items.length);
      if(parsed.error){
        // Say what the reply actually looked like, so the next failure is
        // diagnosable from the log alone rather than by guesswork.
        console.error(`  Reply had ${partCount} part(s), finishReason ${finishReason || 'unknown'}, ${text.length} chars.`);
        if(finishReason === 'MAX_TOKENS'){
          return { error: 'Gemini ran out of output tokens mid-answer (lower AI_BATCH_SIZE, or raise AI_MAX_OUTPUT)' };
        }
      }
      return parsed;
    }

    // An option this model doesn't support shouldn't cost us the run —
    // drop back to the plain request and try once more before giving up.
    if(res.status === 400 && strict){
      const why = (await res.text()).slice(0, 300);
      console.log('  Gemini rejected the strict JSON request — retrying in plain mode.');
      console.log(`    (${why})`);
      strict = false;
      body = geminiBody(items, strict);
      continue;
    }

    const errText = (await res.text()).slice(0, 500);
    if(isRetryable(res.status) && attempt < AI_MAX_RETRIES){
      // Google usually says exactly how long to wait — use that if present.
      const hinted = /"retryDelay"\s*:\s*"(\d+)s"/.exec(errText);
      const backoff = backoffMs(attempt, res.status, hinted ? parseInt(hinted[1], 10) : 0);
      console.log(`  Gemini ${res.status} — waiting ${Math.round(backoff/1000)}s, retry ${attempt + 1}/${AI_MAX_RETRIES}.`);
      await sleep(backoff);
      continue;
    }
    console.error(`  Gemini API error ${res.status}:`, errText);
    const hint = fatalHint(res.status);
    return {
      error: `Gemini HTTP ${res.status}${hint ? ' — ' + hint : ''}`,
      fatal: isFatal(res.status),
      transient: isTransient(res.status),
    };
  }
  return { error: 'Gemini failed after all retries', transient: true };
}

async function askClaude(items){
  const body = JSON.stringify({
    model: process.env.CLAUDE_MODEL || 'claude-haiku-4-5-20251001',
    max_tokens: AI_MAX_OUTPUT || (1500 + items.length * 220),
    messages: [{ role: 'user', content: buildBatchPrompt(items) }],
  });

  for(let attempt = 0; attempt <= AI_MAX_RETRIES; attempt++){
    await paceAICall();
    let res;
    try{
      res = await fetch('https://api.anthropic.com/v1/messages', {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-api-key': ANTHROPIC_API_KEY,
          'anthropic-version': '2023-06-01',
        },
        body,
      });
    } catch(e){
      if(attempt < AI_MAX_RETRIES){ await sleep(backoffMs(attempt, 0)); continue; }
      return { error: `network error reaching Claude: ${e.message}`, transient: true };
    }

    if(res.ok){
      const data = await res.json();
      const text = data.content?.[0]?.text?.trim() || '';
      if(!text) return { error: 'Claude returned an empty response' };
      return parseBatchResponse(text, items.length);
    }

    const errText = (await res.text()).slice(0, 500);
    if(isRetryable(res.status) && attempt < AI_MAX_RETRIES){
      const backoff = backoffMs(attempt, res.status);
      console.log(`  Claude ${res.status} — waiting ${Math.round(backoff/1000)}s, retry ${attempt + 1}/${AI_MAX_RETRIES}.`);
      await sleep(backoff);
      continue;
    }
    console.error(`  Claude API error ${res.status}:`, errText);
    const hint = fatalHint(res.status);
    return {
      error: `Claude HTTP ${res.status}${hint ? ' — ' + hint : ''}`,
      fatal: isFatal(res.status),
      transient: isTransient(res.status),
    };
  }
  return { error: 'Claude failed after all retries', transient: true };
}

async function askForPriceMoves(items){
  if(AI_PROVIDER === 'claude') return askClaude(items);
  return askGemini(items);
}

// Price a batch, then make ONE follow-up call for anything the model
// left out. A model that drops the last two matches of a ten-match list
// is a normal failure mode, and re-asking for just those two is far
// cheaper than discarding eight good answers and starting over.
//
// Returns { moves: Map(originalIndex -> move), error?: '<why>' }.
// An error means the whole batch failed; a Map short of some entries
// means those specific matches couldn't be priced.
async function priceBatch(items){
  const first = await askForPriceMoves(items);
  if(first.error) return {
    moves: new Map(), error: first.error,
    fatal: !!first.fatal, transient: !!first.transient,
  };

  const moves = first.moves;
  const missing = items.map((_, i) => i).filter(i => !moves.has(i));
  if(missing.length === 0) return { moves };

  console.log(`  ${missing.length} of ${items.length} came back unpriced — asking again for just those.`);
  const retry = await askForPriceMoves(missing.map(i => items[i]));
  if(!retry.error){
    // Indexes in the retry are positions within `missing`, so map back.
    for(const [retryIdx, move] of retry.moves) {
      const originalIdx = missing[retryIdx];
      if(originalIdx !== undefined) moves.set(originalIdx, move);
    }
  }
  return { moves };
}
// ============================================================

// One query per league, cached — instead of one query per team per
// match. The old version couldn't tell a failed read apart from "team
// not found", which is exactly the confusion this whole fix is about,
// so a read failure now caches null and is reported as its own thing.
const leagueCache = new Map();
async function getLeagueTeams(league){
  if(leagueCache.has(league)) return leagueCache.get(league);
  const { data, error } = await supabase.from('teams').select('*').eq('league', league);
  if(error){
    console.error(`  Could not read teams for league "${league}":`, error.message);
    leagueCache.set(league, null);   // null = read failed, NOT "no teams"
    return null;
  }
  leagueCache.set(league, data || []);
  return data || [];
}

export function findTeamRow(teams, teamName, isUCL){
  if(!teams) return null;
  const siteKey = (t) => fold(isUCL ? t.name.replace(' (UCL)', '') : t.name);
  // Candidates are tried in order, so an intentional alias still wins over
  // a coincidental match on the raw name.
  for(const key of candidateKeys(teamName, isUCL)){
    const hit = teams.find(t => siteKey(t) === key);
    if(hit) return hit;
  }
  return null;
}

// A match counts as "already handled" only if it produced a real result.
// Rows marked 'skipped' (no team matched, or the AI call failed) are
// deliberately NOT counted, so that once you add a missing alias the
// next run picks those matches up again instead of ignoring them forever.
async function alreadyLogged(matchId){
  const { data } = await supabase.from('match_events')
    .select('id, status').eq('source_match_id', String(matchId)).maybeSingle();
  return !!data && data.status !== 'skipped';
}

// Clear out a previous 'skipped' row for this match so the retry can
// insert a fresh one (source_match_id is unique, so the old row must go).
async function clearSkipped(matchId){
  await supabase.from('match_events').delete()
    .eq('source_match_id', String(matchId)).eq('status', 'skipped');
}

// Every skipped row now carries WHY. Without this, the admin page had
// to guess, and it guessed "no team matched" for every skip — including
// the ones that were really a failed AI call.
async function logSkip(baseRow, reason){
  const { error } = await supabase.from('match_events')
    .insert({ ...baseRow, status: 'skipped', skip_reason: reason });
  if(error) console.error('  Could not write the skipped row:', error.message);
}

// ============================================================
// Fixtures for the trading lock
//
// Records every match in the covered competitions from 2 days ago to 7
// days ahead, with its kickoff time, in the `fixtures` table. The
// database's trade() function uses it to refuse trades on a club from
// kickoff until that match's result has been priced, so nobody can
// trade on a score the price doesn't show yet.
//
// One football-data request covers every competition. If it fails, the
// run carries on pricing as normal; locks just use the last fixtures
// saved.
// ============================================================
// True when a PostgREST/Postgres error says one of these columns doesn't
// exist. Both forms quote the column name:
//   PGRST204: Could not find the 'stage' column of 'fixtures' in the schema cache
//   42703:    column "stage" of relation "fixtures" does not exist
export function isMissingColumnError(error, names){
  if(!error) return false;
  const code = String(error.code || '');
  const message = String(error.message || '');
  if(code !== 'PGRST204' && code !== '42703' && !/column/i.test(message)) return false;
  return names.some(n => message.includes(`'${n}'`) || message.includes(`"${n}"`));
}

const FIXTURES_DAYS_BACK = 2;
const FIXTURES_DAYS_AHEAD = 7;   // the feed allows at most 10 days per request

async function syncFixtures(){
  const day = 24 * 60 * 60 * 1000;
  const from = new Date(Date.now() - FIXTURES_DAYS_BACK * day).toISOString().slice(0, 10);
  const to = new Date(Date.now() + FIXTURES_DAYS_AHEAD * day).toISOString().slice(0, 10);
  const codes = Object.keys(COMPETITIONS).join(',');
  const data = await footballData(`matches?competitions=${codes}&dateFrom=${from}&dateTo=${to}`, 'fixtures');
  if(!data){ console.log('Fixtures: could not fetch them. Trading locks use the last saved list.'); return; }

  const rows = [];
  for(const m of data.matches || []){
    const code = m.competition?.code;
    const leagueKey = COMPETITIONS[code];
    if(!leagueKey || !m.utcDate) continue;
    const teams = await getLeagueTeams(leagueKey);
    if(teams === null) continue;
    const isUCL = code === 'CL';
    // Cup draws can list a fixture before both teams are known.
    const home = m.homeTeam?.name ? findTeamRow(teams, m.homeTeam.name, isUCL) : null;
    const away = m.awayTeam?.name ? findTeamRow(teams, m.awayTeam.name, isUCL) : null;
    if(!home && !away) continue;   // neither club is on the site, nothing to lock
    let leg = null;
    if(isUCL && NEXT_STAGE[m.stage]){
      const { stageMatches } = await clStageContext(footballData, m.stage);
      leg = legOf(m, stageMatches || []);
    }
    rows.push({
      source_match_id: String(m.id),
      competition: code,
      home_team_id: home?.id || null,
      away_team_id: away?.id || null,
      home_team_name: m.homeTeam?.name || null,
      away_team_name: m.awayTeam?.name || null,
      kickoff: m.utcDate,
      feed_status: m.status || null,
      stage: m.stage || null,
      leg,
      updated_at: new Date().toISOString(),
    });
  }

  if(rows.length){
    let { error } = await supabase.from('fixtures').upsert(rows, { onConflict: 'source_match_id' });
    // Before supabase-ucl-stages.sql has been run the table has no stage or
    // leg columns. Save the rows without them rather than lose every lock.
    if(error && isMissingColumnError(error, ['stage', 'leg'])){
      const plain = rows.map(({ stage, leg, ...rest }) => rest);
      ({ error } = await supabase.from('fixtures').upsert(plain, { onConflict: 'source_match_id' }));
      if(!error) console.log('Fixtures saved without stage and leg — run supabase-ucl-stages.sql in Supabase.');
    }
    if(error){
      console.error('Fixtures: could not save them —', error.message);
      console.error('  If this says the table does not exist, run supabase-price-lag-lock.sql in Supabase.');
      return;
    }
  }
  // Keep the table small. Locks never look further back than 72 hours.
  const cutoff = new Date(Date.now() - 30 * day).toISOString();
  await supabase.from('fixtures').delete().lt('kickoff', cutoff);
  console.log(`Fixtures: ${rows.length} match(es) from ${from} to ${to} saved for trading locks.`);
}

// Open clubs on the Champions League tab that this season's competition
// doesn't have. Only once the run has the CL table (it's fetched only when
// there was something to price), and only as a pointer for the admin.
async function logNonEntrants(){
  const cache = standingsCaches.get(footballData);
  const standings = cache && cache.get('CL');
  if(!standings) return;
  const teams = await getLeagueTeams(COMPETITIONS.CL);
  if(!teams) return;
  const entered = new Set();
  for(const row of standings.values()){
    const hit = findTeamRow(teams, row.name, true);
    if(hit) entered.add(hit.id);
  }
  const missing = teams.filter(t => sideIsOpen(t) && !entered.has(t.id)).map(t => t.name).sort();
  if(!missing.length) return;
  console.log(`\nOn your Champions League tab but not in this season's competition: ${missing.join(' · ')}`);
  console.log('  Use Close and refund in admin.');
}

async function main(){
  if(!FOOTBALL_DATA_API_KEY || !SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY){
    console.error('Missing a required environment variable (football-data / Supabase). Check your GitHub Secrets.');
    console.error(`  FOOTBALL_DATA_API_KEY set: ${!!FOOTBALL_DATA_API_KEY}`);
    console.error(`  SUPABASE_URL set: ${!!SUPABASE_URL}`);
    console.error(`  SUPABASE_SERVICE_ROLE_KEY set: ${!!SUPABASE_SERVICE_ROLE_KEY}`);
    process.exit(1);
  }
  if(AI_PROVIDER === 'gemini' && !GEMINI_API_KEY){ console.error('AI_PROVIDER is gemini but GEMINI_API_KEY is not set.'); process.exit(1); }
  if(AI_PROVIDER === 'claude' && !ANTHROPIC_API_KEY){ console.error('AI_PROVIDER is claude but ANTHROPIC_API_KEY is not set.'); process.exit(1); }

  supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

  console.log(`Using AI provider: ${AI_PROVIDER}${AI_PROVIDER === 'gemini' ? ` (${GEMINI_MODEL})` : ''}`);
  console.log(`Batching: up to ${AI_BATCH_SIZE} match(es) per AI call.`);
  console.log(`Pacing: one AI call per ${AI_MIN_GAP_MS}ms, up to ${AI_MAX_RETRIES} retries each.`);
  console.log(AUTO_APPLY
    ? `Auto-apply: ON — moves up to ${AUTO_APPLY_MAX_PCT}% applied immediately, anything larger held for review.`
    : 'Auto-apply: OFF — every change waits for approval in admin.');

  try { await syncFixtures(); }
  catch(err){ console.error('Fixtures: failed —', err.message, '— carrying on with pricing.'); }

  // Champions League stage results nobody approved or rejected within 12
  // hours apply as proposed. Every run, whatever AUTO_APPLY says.
  try{
    const { data: overdue, error } = await supabase.rpc('apply_overdue_stage_events');
    if(error) console.error('Stage results: could not apply the overdue ones —', error.message, '— carrying on.');
    else console.log(`Stage results: ${overdue || 0} left waiting 12 hours applied as proposed.`);
  } catch(err){
    console.error('Stage results: could not apply the overdue ones —', err.message, '— carrying on.');
  }

  const now = new Date();
  const dateTo = now.toISOString().slice(0,10);
  const dateFrom = new Date(now.getTime() - LOOKBACK_DAYS*24*60*60*1000).toISOString().slice(0,10);
  console.log(`Window: ${dateFrom} to ${dateTo}`);

  const summary = { considered: 0, applied: 0, held: 0, pending: 0, noTeam: 0, aiFailed: 0, dbFailed: 0, deferred: 0 };
  let deferredNote = '';         // why the run stopped, if it did
  const unmatched = new Map();   // competition code -> Set of unresolved feed names
  const leagueNames = new Map(); // competition code -> the team names actually on the site
  let aiFailStreak = 0;
  let aborted = false;

  for(const [code, leagueKey] of Object.entries(COMPETITIONS)){
    if(aborted) break;
    console.log(`\nChecking ${code} (${leagueKey})...`);
    const matches = await fetchFinishedMatches(code, dateFrom, dateTo);
    if(matches === null){ console.log('  Skipping this competition — the data feed errored.'); continue; }
    console.log(`  ${matches.length} finished match(es) found in range.`);

    // ---- Phase 1: work out which matches actually need pricing ----
    // Everything resolvable without the AI is settled here, so the batch
    // we send contains only matches that genuinely need an answer.
    const toPrice = [];
    for(const match of matches){
      const matchId = String(match.id);
      if(await alreadyLogged(matchId)){ continue; }
      // If this match was skipped on an earlier run, remove that row so the
      // retry below can insert fresh (source_match_id is unique).
      await clearSkipped(matchId);

      const homeScore = match.score?.fullTime?.home;
      const awayScore = match.score?.fullTime?.away;
      if(homeScore == null || awayScore == null) continue;

      summary.considered++;
      const isUCL = code === 'CL';
      const teams = await getLeagueTeams(leagueKey);
      const homeFound = findTeamRow(teams, match.homeTeam.name, isUCL);
      const awayFound = findTeamRow(teams, match.awayTeam.name, isUCL);
      // A closed club is on the site but takes no more price moves, so it
      // is left out of the event the same way an unmatched club is.
      const homeTeam = sideIsOpen(homeFound) ? homeFound : null;
      const awayTeam = sideIsOpen(awayFound) ? awayFound : null;

      const baseRow = {
        source_match_id: matchId,
        competition: code,
        home_team_name: match.homeTeam.name,
        away_team_name: match.awayTeam.name,
        home_score: homeScore,
        away_score: awayScore,
        match_date: match.utcDate,
        home_team_id: homeTeam?.id || null,
        away_team_id: awayTeam?.id || null,
        ai_provider: AI_PROVIDER,
      };

      // A failed teams read is NOT a naming problem, and the two have
      // completely different fixes — so never report it as one.
      if(teams === null){
        console.log(`  ${match.homeTeam.name} v ${match.awayTeam.name} — could not read the ${leagueKey} teams from the database.`);
        await logSkip(baseRow, `Could not read the "${leagueKey}" teams from the database. This is a connection problem, not a team-name problem.`);
        summary.dbFailed++;
        continue;
      }

      const noteUnmatched = (side, feedName) => {
        console.log(`  Could not match ${side} team "${feedName}" (${leagueKey}).`);
        console.log(`    Tried: ${candidateKeys(feedName, code === 'CL').map(k => `"${k}"`).join(', ')}`);
        if(!unmatched.has(code)) unmatched.set(code, new Set());
        unmatched.get(code).add(feedName);
        // Record what the league actually holds, so the summary can show
        // the two lists side by side instead of leaving you to guess.
        if(!leagueNames.has(code)) leagueNames.set(code, (teams || []).map(t => t.name).sort());
      };
      if(homeFound && !homeTeam) console.log(`  ${homeFound.name} is closed, not priced.`);
      if(awayFound && !awayTeam) console.log(`  ${awayFound.name} is closed, not priced.`);
      if(!homeFound) noteUnmatched('home', match.homeTeam.name);
      if(!awayFound) noteUnmatched('away', match.awayTeam.name);

      if(!homeTeam && !awayTeam && (homeFound || awayFound)){
        console.log(`  ${match.homeTeam.name} v ${match.awayTeam.name} — nothing open on the site to price, skipped.`);
        continue;
      }
      if(!homeTeam && !awayTeam){
        await logSkip(baseRow,
          `Neither "${match.homeTeam.name}" nor "${match.awayTeam.name}" matched a team in your ${leagueKey} tab — add the clubs, or add an alias for them.`);
        summary.noTeam++;
        continue;
      }

      // Champions League: work out the stage context before pricing. If the
      // stage result can't be settled yet, the match is left unwritten so
      // its clubs stay locked and the next run tries again.
      let stageCtx = null;
      if(isUCL && isStageMatch(match)){
        stageCtx = await clStageContext(footballData, match.stage);
        const listMissing = match.stage === 'LEAGUE_STAGE'
          ? stageCtx.leagueMatches === null
          : stageCtx.stageMatches === null;
        const check = stageFields(match, {
          stageMatches: stageCtx.stageMatches || [],
          leagueMatches: stageCtx.leagueMatches || [],
          table: stageCtx.table,
        }, 0, 0);
        if(check.defer){
          console.log(`  ${match.homeTeam.name} v ${match.awayTeam.name} — waiting for the rest of the final league matchday, left for the next run.`);
          continue;
        }
        if(check.note && (listMissing || (match.stage === 'LEAGUE_STAGE' && !stageCtx.table))){
          console.log(`  ${match.homeTeam.name} v ${match.awayTeam.name} — the feed did not send what the stage result needs (${check.note}), left for the next run.`);
          continue;
        }
      }

      toPrice.push({
        baseRow,
        match,
        stageCtx,
        homeName: match.homeTeam.name,
        awayName: match.awayTeam.name,
        homeScore, awayScore,
        homeRow: homeTeam, awayRow: awayTeam,
        competitionName: match.competition?.name || code,
      });
    }

    if(toPrice.length === 0){ console.log('  Nothing new to price.'); continue; }

    // Only now fetch the table — a league with nothing to price costs no
    // extra API call.
    const standings = await fetchStandings(code);
    const teams = await getLeagueTeams(leagueKey);
    const tableRows = standings ? buildTableRows(standings, teams, code === 'CL') : [];
    if(!standings) console.log('  No standings available for this competition — pricing without table context.');
    for(const it of toPrice){
      it.homeStanding = standings ? standings.get(fold(it.homeName)) : null;
      it.awayStanding = standings ? standings.get(fold(it.awayName)) : null;
      it.tableRows = tableRows;
    }

    // ---- Phase 2: price them in batches ----
    const batchCount = Math.ceil(toPrice.length / AI_BATCH_SIZE);
    console.log(`  ${toPrice.length} match(es) to price — ${batchCount} AI call${batchCount === 1 ? '' : 's'}.`);

    for(let start = 0; start < toPrice.length; start += AI_BATCH_SIZE){
      if(aborted) break;
      const batch = toPrice.slice(start, start + AI_BATCH_SIZE);
      for(const it of batch) console.log(`    ${it.homeName} ${it.homeScore}-${it.awayScore} ${it.awayName}`);

      const { moves, error: batchError, fatal, transient } = await priceBatch(batch);

      if(batchError){
        // A provider-level failure — overloaded, rate limited, unreachable,
        // or misconfigured — says nothing about these matches. Writing a
        // skipped row for each one would fill the approvals queue with
        // permanent-looking failures for something that fixes itself, so
        // leave them unlogged and let the next run pick them up.
        if(transient || fatal){
          console.error(`\n!! Stopping this run — ${batchError}`);
          console.error(`!! ${batch.length} match(es) in this batch deferred, with nothing written.`);
          console.error('!! Everything priced above is saved. The next run picks up the rest.');
          summary.deferred += batch.length;
          deferredNote = batchError;
          aborted = true;
          break;
        }

        // Anything else is the model mishandling this particular request
        // (an unparseable reply that survived a retry), which IS worth a
        // row, because it may not fix itself.
        console.log(`  Batch failed — ${batchError}`);
        for(const it of batch){
          await logSkip(it.baseRow, `AI pricing failed: ${batchError}. The teams matched fine — this is not a naming problem.`);
          summary.aiFailed++;
        }
        aiFailStreak++;
        if(aiFailStreak >= AI_FAIL_STREAK_ABORT){
          console.error(`\n!! ${aiFailStreak} AI calls failed back to back — stopping this run.`);
          console.error('!! Remaining matches are left for the next run, which retries them.');
          aborted = true;
          break;
        }
        continue;
      }
      aiFailStreak = 0;

      for(let i = 0; i < batch.length; i++){
        const it = batch[i];
        const move = moves.get(i);

        if(!move){
          console.log(`  ${it.homeName} v ${it.awayName} — the AI left this one out of its reply.`);
          await logSkip(it.baseRow, 'AI pricing failed: the provider left this match out of its reply, twice. The teams matched fine — this is not a naming problem.');
          summary.aiFailed++;
          continue;
        }

        console.log(`  ${it.homeName} v ${it.awayName}: home ${move.home >= 0 ? '+' : ''}${move.home}% / away ${move.away >= 0 ? '+' : ''}${move.away}% — ${move.reason}`);

        // Champions League stage result: out goes to 0, through gets the
        // AI's move boosted. The stored deltas become the boosted ones.
        let stage = {};
        let stageNote = null;
        if(it.stageCtx){
          if(Number.isFinite(move.home) && Number.isFinite(move.away)){
            const sf = stageFields(it.match, {
              stageMatches: it.stageCtx.stageMatches || [],
              leagueMatches: it.stageCtx.leagueMatches || [],
              table: it.stageCtx.table,
            }, move.home, move.away);
            stage = sf.fields;
            stageNote = sf.note;
          } else {
            stageNote = 'the AI move is not a number';
          }
          if(stageNote) console.log(`    No stage result: ${stageNote}.`);
        }
        const homePct = stage.home_delta_pct ?? move.home;
        const awayPct = stage.away_delta_pct ?? move.away;

        // Only a row with a note carries stage_note, so normal rows still
        // save before supabase-ucl-stages.sql has run.
        const eventRow = {
          ...it.baseRow,
          home_delta_pct: move.home,
          away_delta_pct: move.away,
          ...stage,
          ...(stageNote ? { stage_note: stageNote } : {}),
          ai_reason: move.reason,
          status: 'pending',
        };
        let { data: inserted, error } = await supabase.from('match_events').insert(eventRow).select('id').single();
        if(error && stageNote && isMissingColumnError(error, ['stage_note'])){
          const { stage_note, ...plain } = eventRow;
          ({ data: inserted, error } = await supabase.from('match_events').insert(plain).select('id').single());
          if(!error) console.log('    Saved without the stage note — run supabase-ucl-stages.sql in Supabase.');
        }

        if(error){ console.error('  Failed to log match event:', error.message); summary.dbFailed++; continue; }

        if(holdForStageNote(code, it.match, stageNote)){
          console.log('    Held for your approval: the stage result could not be worked out. Check it, and use Knock out / Crown winners on the Teams tab if needed.');
          summary.held++;
          continue;
        }

        // Stage results (anything past the playoff round) always wait for
        // you; the database applies them as proposed after 12 hours.
        if(needsReview(stage)){
          for(const side of ['home', 'away']){
            const s = stage[`${side}_stage`];
            if(s == null || s === 'playoff') continue;
            const club = it[`${side}Row`] ? it[`${side}Row`].name : it[`${side}Name`];
            const ai = stage[`${side}_ai_pct`];
            const detail = s === 'out'
              ? `AI ${ai}%, price to 0`
              : `AI ${ai}% ×${stage[`${side}_multiplier`]} = ${stage[`${side}_delta_pct`]}%`;
            console.log(`    Stage result held for your approval: ${club} ${s} (${detail})`);
          }
          summary.held++;
          continue;
        }

        if(!AUTO_APPLY){
          console.log('    Logged for admin approval.');
          summary.pending++;
          continue;
        }

        // Only apply on our own if BOTH sides are within the safe band.
        const biggest = Math.max(Math.abs(homePct), Math.abs(awayPct));
        if(biggest > AUTO_APPLY_MAX_PCT){
          console.log(`    Held for review — ${biggest}% exceeds the ${AUTO_APPLY_MAX_PCT}% auto-apply limit.`);
          summary.held++;
          continue;
        }

        const { error: applyErr } = await supabase.rpc('auto_apply_match_event', { p_event_id: inserted.id });
        if(applyErr){ console.error('    Auto-apply failed, left pending:', applyErr.message); summary.pending++; }
        else { console.log('    Applied automatically.'); summary.applied++; }
      }
    }
  }

  // ---------- Run summary ----------
  console.log('\n============ RUN SUMMARY ============');
  console.log(`Matches considered:        ${summary.considered}`);
  console.log(`Applied automatically:     ${summary.applied}`);
  console.log(`Held for your review:      ${summary.held}`);
  console.log(`Waiting for approval:      ${summary.pending}`);
  console.log(`Skipped — no team matched: ${summary.noTeam}`);
  console.log(`Skipped — AI call failed:  ${summary.aiFailed}`);
  console.log(`Skipped — database error:  ${summary.dbFailed}`);
  console.log(`Deferred to the next run:  ${summary.deferred}`);

  if(summary.deferred > 0){
    console.log(`\nThis run stopped early: ${deferredNote}`);
    console.log('That is the AI provider, not your data. No rows were written for the');
    console.log('deferred matches, so nothing appears in Price Approvals and the next');
    console.log('run prices them normally. If it was a 503, Google was overloaded —');
    console.log('it clears on its own, usually within minutes.');
  }

  if(unmatched.size){
    console.log('\n--- Names the feed sent that your site has nothing for ---');
    for(const [code, names] of unmatched){
      console.log(`\n  ${code} (${COMPETITIONS[code]})`);
      console.log('  The feed sent these, and nothing on your site matched:');
      for(const n of [...names].sort()) console.log(`    ${n}`);
      const onSite = leagueNames.get(code);
      if(onSite && onSite.length){
        console.log(`  Your ${COMPETITIONS[code]} tab currently holds:`);
        console.log(`    ${onSite.join(' · ')}`);
      }
      console.log('  Fix: rename the club in admin to match the feed, or add an alias:');
      for(const n of [...names].sort()) console.log(`    '${n.replace(/'/g, "\\'")}': '<your site name>',`);
    }
  }

  await logNonEntrants();

  if(summary.aiFailed > 0){
    console.log('\nNOTE: the AI-failed skips above are NOT a team-name problem. If they are');
    console.log('all HTTP 429, the free Gemini tier is rate-limiting — raise AI_MIN_GAP_MS');
    console.log('(try 8000) or wait for the daily quota to reset. Skipped matches retry');
    console.log('automatically on the next run, so no result is lost.');
  }
  console.log('=====================================');
  console.log(AUTO_APPLY
    ? '\nDone. Anything held for review is in admin.html -> Price Approvals.'
    : '\nDone. Review pending price changes in admin.html -> Price Approvals.');

  if(aborted) process.exit(1);
}

// Run only when called directly: import-players.js imports the team-name
// matching above.
if(import.meta.url === `file://${process.argv[1]}`){
  main().catch(err=>{ console.error('Fatal error:', err); process.exit(1); });
}
