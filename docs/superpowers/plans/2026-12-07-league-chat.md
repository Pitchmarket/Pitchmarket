# League Chat Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every league gets a members-only chat at the bottom of its page. It includes deletes, spam limits, an unread dot, automatic weekly result posts, and an admin "Recent chat" list.

**Architecture:**
- Two new tables, plus security-definer functions that are the only way in (revoke/grant, as everywhere else).
- The site polls every 15 s for messages newer than the last one it holds, while the league page is open and the tab is visible.
- `close_matchweeks` writes the automatic posts inside an isolated block.

**Tech Stack:** Supabase Postgres (plpgsql), vanilla JS in `index.html` / `admin.html`, the existing SQL and browser test harnesses.

**Spec:** `docs/superpowers/specs/2026-12-07-league-chat-design.md`

## Global Constraints
- Messages are text only, 1–280 characters after trimming, with control characters removed.
- **Refused messages and their exact error texts:**
  - link (`http`, `www.` or `<word>.<tld>`): `Links aren't allowed in league chat.`
  - blocked word: `Please keep it friendly.`
  - length: `Messages are 1–280 characters.`
  - spam limits:
    - fewer than 3 s after your last message: `Slow down a little.`
    - more than 100 today (UK day): `That's the limit of 100 messages today.`
- Only current members (`league_members.left_at is null and not kicked`) can read or post. Everyone else gets `Not in this league.`
- Who can delete: the author, the league owner, or `is_admin()`. A deleted message comes back as `{deleted: true}` with no body, and shows as "Message deleted".
- The site polls every 15 000 ms, only while the league view is open and `document.visibilityState === 'visible'`. It asks only for ids greater than the newest it holds.
- **Automatic posts** run once per league per closed scored week. Exact texts:
  - Classic: `Week ending <D Mon>: <name> topped the league with <+x.x>%.`
  - H2H: `Week ending <D Mon> results: <A> beat <B>, <C> drew with <D>.`

  They are written with `user_id null, kind 'system'`. Void weeks post nothing. A failure must never roll back scoring.
- SQL ships in a new `supabase-chat-1.sql`: safe to run twice, wrapped in begin/commit, and byte-identical inside `supabase-schema.sql`. Every function uses `security definer` and `set search_path = public`, revokes from public/anon/authenticated, and grants as stated.
- The site and admin must work before the SQL runs. A missing function means no chat box and no console errors shown to players.
- Every message body and name is escaped in the HTML.
- The season reset leaves chat tables alone.
- Commit trailers: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` and `Claude-Session: https://claude.ai/code/session_01RhqBjAm8kHCUW56x4XzDiw`.

## Review Focus
1. A player is kicked while the league page is open. The next poll gets `Not in this league.`, and the page stops polling and hides the chat. It must not keep retrying.
2. Two tabs or a double-click send the same message twice within 3 s. The second is refused, and the box keeps its text.
3. A message containing `<img src=x onerror=alert(1)>` or `&amp;`. It shows literally, with no HTML.
4. Automatic posts when `close_matchweeks` runs twice, or closes several weeks at once. There is exactly one post per league per week, and none for a void week.
5. The league list loads before `supabase-chat-1.sql` has run, because the old `my_leagues` has no `unread`. The list still renders with no dot.

---

### Task 1: Chat tables and functions (SQL)
**Files:** Create `supabase-chat-1.sql`, `tests/sql/chat.test.sql`. Modify `supabase-schema.sql` and `supabase-season-reset.sql` (comment only: chat is kept).

**Produces:**
- `league_messages(id bigserial pk, league_id bigint not null references leagues on delete cascade, user_id uuid null references auth.users on delete set null, kind text not null check (kind in ('user','system')), body text not null, created_at timestamptz not null default now(), deleted_at timestamptz, deleted_by uuid)`
  - index `(league_id, id)`
  - index `(user_id, created_at)`
  - RLS enabled, no policies
- `league_chat_reads(user_id uuid, league_id bigint, last_seen_id bigint not null, primary key(user_id, league_id))`, RLS on
- **`league_chat(p_league bigint, p_after bigint default null) returns jsonb`**
  - Returns `{messages:[{id, kind, name, is_me, can_delete, deleted, body, created_at}], can_post:true}`.
  - Without `p_after`, the latest 50, oldest first. With `p_after`, all ids greater than it, up to 200.
  - Upserts `league_chat_reads` to the newest id it returns.
  - `name` comes from the same display-name source `league_detail` uses. It is null for system messages.
  - Granted to authenticated.
- **`league_chat_send(p_league bigint, p_body text) returns bigint`** (the new id). It applies every check and exact error in Global Constraints. Granted to authenticated.
- **`league_chat_delete(p_message bigint) returns void`.** Stamps `deleted_at` and `deleted_by`. Refuses with `You can't delete that message.` Granted to authenticated.
- **`chat_text_ok(p_body text) returns text`** (cleaned text or raises). Holds the link regex and a short blocked-word list (slurs and the strongest swears). Matching is case-insensitive and on whole words. Internal: no grant.
- **`my_leagues()`** gains a column `unread boolean`: there is a message newer than your `last_seen_id`, not yours and not deleted.
  - Drop and recreate the function, because its return type changes.
  - Keep all existing columns and their order. Add `unread` last.
  - Keep its grants.
- [ ] **Test** (`tests/sql/chat.test.sql`, using the harness and helper style of `tests/sql/leagues-membership.test.sql`):
  - **Members:**
    - A member sends, and reads back their message with `is_me` true and `can_delete` true.
    - Another member sees it with `is_me` false and `can_delete` false. The owner sees `can_delete` true.
    - A non-member reading or sending gets `Not in this league.`
    - A kicked member, and a member who left, both get `Not in this league.`
  - **Text checks:**
    - 281 characters, and whitespace only, get the length error.
    - `see www.x.com` and `http://a` get the link error.
    - A blocked word gets `Please keep it friendly.`, and a word merely containing it (e.g. "Scunthorpe") passes.
  - **Spam limits:**
    - A second send within 3 s gets `Slow down a little.`
    - The 101st send in a UK day gets the daily-limit error. Insert 100 back-dated rows directly to set this up.
  - **Reading:**
    - `p_after` returns only newer messages.
    - After a read, `my_leagues().unread` is false. Another member's new message makes it true. Your own new message doesn't.
  - **Deletes:**
    - The author can delete. A non-author member gets `You can't delete that message.`
    - A deleted message comes back with `deleted` true and a null body.
  - **Safety:** the file runs twice, and anon cannot execute any of the functions.
- [ ] Run it and see it fail. Implement. Run the full SQL suite (`PGHOST=/var/tmp/pmpg PGPORT=5433 tests/run-sql-tests.sh`) and confirm every file passes. Commit.

### Task 2: Automatic weekly posts and the admin functions (SQL)
**Files:** Modify `supabase-chat-1.sql` and `supabase-schema.sql`. Create `tests/sql/chat-auto.test.sql`.

**Consumes:** the Task 1 tables.

**Produces:**
- **`chat_week_posts(p_week date) returns integer`** (posts written). Internal, no grant.
  - For each league with at least 2 current members, it posts the texts from Global Constraints.
  - Classic: the top % among members' `player_week_scores`, using the same ranking `league_player_of_week` uses. Ties are joined with " and ".
  - H2H: that league's `h2h_fixtures` rows for the week with status `scored`. Byes are skipped.
  - At most one post per league and week. Enforce this with a unique index on `(league_id, (body))`, or a `chat_week_posts_done(league_id, week_end)` table, whichever is cleaner.
- **`close_matchweeks`** calls `chat_week_posts(v_week)` for each scored week inside `begin … exception when others then raise warning 'Chat posts failed: %', sqlerrm; end;`.
  - Re-emit the whole function in `supabase-chat-1.sql` and in the schema.
  - Keep its body identical apart from that block.
- **`admin_recent_chat(p_limit integer default 100) returns jsonb`.** A list of `{id, league_name, name, body, deleted, created_at}`, newest first. It raises unless `is_admin()`. Granted to authenticated.
- `league_chat_delete` already allows the admin (Task 1).
- [ ] **Test:**
  - **Posts:**
    - A scored Classic week posts `Week ending 14 Dec: Sam topped the league with +6.2%.`
    - An H2H week posts the results line.
  - **Duplicates and void weeks** (Review Focus 4):
    - Running `close_matchweeks` again posts nothing new.
    - A void week posts nothing.
    - A league with 1 member gets no post.
  - **Failure isolation:** a forced failure in `chat_week_posts` still leaves the week scored. Force it, for example, by renaming `league_messages` inside the test transaction.
  - **Admin:** `admin_recent_chat` works for the admin and raises for a normal player.
- [ ] Run it and see it fail. Implement. Run the full SQL suite and confirm it passes. Commit.

### Task 3: The chat on the league page (site)
**Files:** Modify `index.html`. Create `tests/browser/chat.mjs`. Follow the routes and session pattern in `tests/browser/leagues.mjs`.

**Consumes:** `league_chat`, `league_chat_send`, `league_chat_delete`, `my_leagues().unread`.

**What it does:**
- **Placement:** a "Chat" section at the end of `lgRenderView`. It loads with the first `league_chat` call after the view renders, and does not delay the table.
- **Message rows:**
  - Each row shows the name, a time (today `HH:MM`, otherwise `Ddd HH:MM`, in UK time) and the body.
  - System messages are styled as a centred note.
  - Your own messages are aligned right, or tinted.
  - A small "Delete" button shows where `can_delete` is true. It asks to confirm, then refreshes.
- **Input and sending:**
  - A text box with a 280-character limit and a live counter, plus a Send button. Enter sends; Shift+Enter is not needed.
  - While a send is in flight, Send is disabled.
  - On error, show the server's message under the box and keep the text (Review Focus 2).
  - On success, clear the box and fetch new messages.
- **Polling:**
  - Poll every 15 s with `p_after` set to the newest id held. Append new messages, and scroll to the bottom only if the user was already near the bottom.
  - Stop polling when the view closes, the league changes, the user signs out or the tab is hidden. Resume, with an immediate fetch, when the tab becomes visible.
  - If the reply is `Not in this league.`, stop polling and replace the chat with that text (Review Focus 1).
- **Before the SQL runs:** if `league_chat` errors with "function does not exist" (PGRST202 / 42883), hide the chat section and stop polling, silently.
- **Unread dot:** "My leagues" shows a dot on rows where `unread` is true. A missing `unread` means no dot (Review Focus 5). Opening the league clears it on the next list load.
- [ ] **Test** (`tests/browser/chat.mjs`, with stubbed RPCs):
  - The chat renders the messages.
  - A message body `<img src=x onerror=alert(1)>` shows as text, and no `img` element exists inside the chat (Review Focus 3).
  - Sending calls `league_chat_send` with the trimmed text and clears the box.
  - A refused send shows `Slow down a little.` and keeps the text.
  - A poll after 15 s asks with `p_after` = the last id. Use Playwright's clock or a shortened interval hook, whichever the harness supports.
  - `Not in this league.` stops further calls.
  - A missing function hides the chat.
  - The list shows a dot for `unread:true` and none when the field is missing.
  - The layout has no sideways scroll at 320 px.
- [ ] Run it and see it fail. Implement. Run all browser tests (start the server with `(cd /home/user/pitchmarket && setsid nohup python3 -m http.server 8765 --bind 127.0.0.1 >/dev/null 2>&1 &)`, then each `node tests/browser/*.mjs`) and the Node suite. All must pass. Commit.

### Task 4: Admin "Recent chat" and the docs
**Files:** Modify `admin.html`, `README.md`, and `tests/browser/` (extend the admin test that best matches, or add `admin-chat.mjs`).

**Consumes:** `admin_recent_chat`, `league_chat_delete`.

**What it does:**
- **Admin "Recent chat" section:**
  - Placed in admin's existing style and navigation. It lists the latest 100 messages with league, name, time and body, all escaped.
  - Each message that isn't deleted has a Delete button: confirm, call `league_chat_delete`, then reload.
  - Deleted messages show "Deleted".
  - If the function is missing, show "Run supabase-chat-1.sql to turn on league chat."
- **README:** a short plain-English "League chat" section:
  - what it does
  - run `supabase-chat-1.sql` once
  - owner and admin deletes
  - the limits
  - the automatic weekly posts
  - the Christmas reset keeps chat
- [ ] **Test:**
  - Admin renders the list.
  - Delete calls `league_chat_delete` with the id.
  - A missing function shows the hint.
  - An HTML body is escaped.
- [ ] Run it and see it fail. Implement. Run the browser tests and confirm they pass. Commit.
