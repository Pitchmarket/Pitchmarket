# Emails part 2: AI voice, badges and reliable sending

_6 Dec 2026. Agreed in conversation with the owner. Calls the builder (Claude) made are marked "(builder's call)". Builds on `docs/superpowers/specs/2026-11-28-emails-design.md`, whose "AI writing" rules still apply._

## Why
The emails are correct but flat. The owner's test email "just felt kind of flat; the formatting was good". The goal is for players to actually want to read the Monday recap and Thursday preview, so they come back. The owner has also never received a scheduled email, because GitHub ran the send jobs hours late or not at all.

## Goals
1. **Sending happens.**
   - Each email goes out on its day even when GitHub's scheduler is hours late.
   - Players never get it twice.
2. **Voice B: "matey banter".** The headline (subject) and a short intro of 2–3 sentences are written by the AI for each player, from that player's moments.
   - Owner-approved example: "Arsenal turned up and so did your portfolio, up 5.8%. You're 2nd in Office now, breathing down Sam's neck. One good weekend and that top spot's yours."
   - Fun, with light rivalry. Never mocking. It must still read well for a player who is losing.
3. **Achievements in the Monday recap:**
   - badges and milestone levels earned last week
   - how many weekly challenges were done (e.g. "2 of 3")
   - the coins they paid
4. **Layout:** keep the current layout, which the owner likes. Small polish only (builder's call):
   - the AI intro sits at the top as the lead paragraph
   - the moment lines below become a short "This week" list
   - a clear "Open PitchMarket" button

## Non-goals
- Learning which moments a player clicks on, and click tracking. Those are the rest of the original part 2, for later.
- Pro/Ultimate extras such as win chances and "the AI's take". Those are part 3.
- New email types, alerts or last-chance emails.
- A redesign.

## Anti-goals
- **An invented number.** The AI never produces prices, percentages, positions, counts or odds.
  - Any figure in its text that isn't in the facts it was given means that player gets the plain template wording.
  - The existing rule from the November design.
- **An email that doesn't go out because the AI failed.** A Gemini outage, a timeout or a bad answer means template wording. The email still sends.
- **Anything sent to the AI that identifies a player beyond their display name.** No email addresses and no ids. Other players' display names appear only as they already do in the moments.
- **Swearing, pressure tactics ("sell now!"), or anything implying real money.**
- **Breaking the layout.** The AI writes plain text only. It is escaped and placed into fixed slots; it never writes HTML.
- **Two copies of an email to one player.** The hourly runs rely on the existing `email_log` check.

## Approaches
- **A. The AI writes each email at send time (chosen).**
  - `send-emails.js` already builds each player's moments. It sends them to Gemini in batches and gets back a subject and an intro for each player.
  - A number check is applied, with the template as fallback.
  - It's cheap: about one call per 10–20 players, inside Gemini's free tier.
- **B. An AI-written phrase library mixed by the script.** Free and predictable, but repetitive, and it can't react to specifics like "Sam's 0.3% ahead". Rejected.
- **C. Fully AI-written emails, layout included.** The most varied, but it risks the formatting the owner likes, and is hard to keep safe. Rejected.

## Decided
- Voice B, as above.
- Approach A.
- **The hourly fix (owner approved), builder's call on the details:**
  - The workflow runs every hour at an odd minute (`17`), not on the hour, across a wider window:
    - **Monday recap:** UK 07:00–20:59 Monday.
    - **Thursday preview:** UK 18:00–23:59 Thursday and 07:00–13:59 Friday.
  - The first run inside the window sends.
  - Later runs find everyone already logged in `email_log`, send nothing, and say so in the log.
  - The cron lines cover both GMT and BST. `inSendWindow` checks the real UK time, as now.
  - The daily send limit and the reserve for password resets still apply. Runs on Friday count against Friday's limit.
- **AI provider:** the same setup as `update-prices.js`:
  - `AI_PROVIDER`, defaulting to Gemini
  - the `GEMINI_API_KEY` / `GEMINI_MODEL` secrets
  - Claude as the optional alternative
  - the same retry and rate-limit care

  The emails workflow gets those secrets.

## How it behaves
- **For each player to email in a run:**
  - The facts and moments are built as now.
  - Players are batched (builder's call on the size, about 10–20). Each batch is one AI request listing each player's facts and moments as structured data, keyed by a batch-local number, never the player id.
  - The answer is JSON: for each number, a `subject` of at most 70 characters and an `intro` of at most 3 sentences / 400 characters.
- **Validation per player.** The template wording is used when any of these happens:
  - the item is missing or isn't valid JSON
  - it's too long
  - it contains a URL, HTML or markdown
  - it contains a digit sequence or number word that isn't among the supplied figures, after the same formatting the template uses: `5.8%`, `2nd`, `1,234`
  - it contains a blocked word (a small list)
- **The email:**
  - The subject is the AI's, or the template subject.
  - The intro paragraph comes first.
  - Then the existing moment lines (the template's lines, which are always factual) under a "This week" / "This weekend" heading.
  - Then the shares table and the lock lines as now.
  - Then the achievements box (recap only), then the news, then the button.
  - The plain-text version mirrors it.
- **Run summary (`email_runs.notes`):** how many players got AI wording and how many fell back, with the reason counts (bad JSON, number check, AI down…). Admin already shows `notes`, so no admin change is needed beyond showing the two new counts if they're simple (builder's call).
- **Test emails** (`--test`) use the AI too, so the owner can see the voice. A `--no-ai` flag forces the template.
- **Achievements facts** (recap): new fields added to the existing `email_facts`:
  - `badges_week`: the titles and coins of badges and milestone levels earned in the last UK week
  - `weekly_done` and `weekly_of`
  - `achievement_coins_week`

  The box is left out when there's nothing to show. Before `supabase-achievements-1.sql` has run, these are absent and the box is skipped.

## Decided after the builder check (builder's calls)
- **Fresh achievement figures.** Before building each recap recipient's facts, the email job runs that player's achievement check (`sweep_achievements_one`, service role). It's pay-once, so running it twice is harmless. The box is then never stale, even if the nightly job ran late.
- **"Last week" for the box:**
  - last week's weekly challenges, by their week period
  - badges and milestone levels whose `earned_at` falls in last week's UK Monday–Sunday
- **Box contents:**
  - The getting-started badges and milestone levels, by name.
  - "Weekly challenges: 2 of 3 done".
  - "+N coins from achievements this week": the total of every reward paid that week. Labelled as a total, so it doesn't need to match the listed items.
- **Achievements-only recaps.** A player whose only news is achievements earned now gets a recap (`worthSending` counts it).
- **The AI intro may mention achievements.** Badge titles and their numbers are added to the allowed figures.
- **Preview leftovers.** Players cut off by the daily limit on Thursday get the preview from Friday morning, when the new day's limit applies. Late beats never. To avoid sending through the night, the preview window is Thursday 18:00–23:59 and Friday 07:00–13:59 UK.
- **Number check strictness:**
  - Digits and formatted figures must match a supplied figure.
  - A short allow-list of casual words is fine: "one", "a couple", "first", "top", "double", "half". So the owner's sample, "One good weekend and that top spot's yours", passes.
  - Other spelled-out numbers ("seven", "twelve") fail.

## Constraints
- Node scripts in the existing style, with `node:test` tests. No new npm dependencies (use fetch, as `update-prices.js` does).
- Email HTML stays the existing inline-styled single column and escapes every player-supplied and AI-supplied string.
- The SQL change is a new `supabase-emails-2.sql`, safe to run twice, folded into `supabase-schema.sql`, using the definer/search_path/revoke pattern. The script works before it's run (no achievements box).
- Tests never call the real AI. The AI call is injected so tests can stub it.

## Left to the builder
- The exact prompt wording, with the voice B example included as a style sample.
- The batch size and timeouts.
- The number-check details: how numbers are normalised, and the blocked-word list.
- The small layout polish within the existing look.
- The exact cron lines.
