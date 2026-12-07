# League chat

_7 Dec 2026. Agreed in conversation with the owner ("yeah okay thats all good i like this"). Calls the builder (Claude) made are marked "(builder's call)"._

## Why
Leagues and H2H are where the rivalry is. A chat inside each league gives friends somewhere to wind each other up about the table and their trades, and a reason to open the site every day. The owner wants it built quickly.

## Goals
- Each league page gets a chat at the bottom, below the table, Player of the week and H2H.
- Only current members can read and post. Anyone who leaves or is kicked loses access straight away.
- Text only, at most 280 characters. No pictures. Links are blocked (builder's call: this stops spam and keeps it simple).
- New messages appear within about 15 seconds while the league page is open and the tab is visible.
- Deleting:
  - you can delete your own messages
  - the league owner can delete any message in their league
  - admin can delete any message
  - a deleted message shows as "Message deleted"
- Spam limits: at most 1 message every 3 seconds and 100 a day per player.
- A dot on "My leagues" marks a league with messages you haven't seen.
- **Automatic posts (builder's call, since the owner liked the idea without picking).** When a matchweek closes, the game posts one short message into each league:
  - Classic: who topped the week, with their %.
  - H2H: the week's results, e.g. "Alex beat Jo".
  
  No per-trade posts: they'd be noisy and would reveal people's holdings.

## Non-goals
- Pictures, reactions, replies or threads, editing messages, @mentions.
- Emails or push notifications for chat.
- Reporting messages to admin (owner and admin deletes cover it for now).
- Chat outside leagues.

## Anti-goals
- **A stranger reading a league's chat.** Every read goes through a membership check on the server.
- **Abuse that nobody can remove.** Owner and admin can always delete.
- **The page getting slow,** or the database getting hammered by checks for new messages. The page checks only while it is open and visible, and asks only for messages newer than the last one it has.
- **Unescaped text on the page.** Every message is escaped.

## Approaches
- **A. Messages table, server functions, the page checks every 15 s (chosen).** The same pattern as the rest of the site (security definer functions, revoke/grant). It's quick to build and easy to test with the existing SQL and browser tests.
- **B. Supabase Realtime (instant push).** Messages would be instant, but it needs table-level read rules and Realtime publication settings in the dashboard, and it's harder to test here. 15 seconds is fine for banter. Rejected for now; it could be added later.
- **C. A third-party chat service.** It would mean new accounts and costs, and the data would live outside Supabase. Rejected.

## How it behaves
- **Data:**
  - `league_messages` (league, author or null for automatic posts, body, created_at, deleted_at, deleted_by)
  - `league_chat_reads` (player, league, last message seen)
- **Server functions:**
  - read the latest 50, or the ones after a given id: each comes with the display name, whether it's mine, and whether I can delete it. Reading marks the chat as seen.
  - send
  - delete
  - an `unread` flag added to the existing `my_leagues` list
- **Sending is refused,** with a friendly message, when the text is:
  - empty or over 280 characters
  - a link
  - a word on a small blocked list (builder's call: kept short and obvious)
  - over the spam limits
- **Automatic posts** are written inside `close_matchweeks`, wrapped so a failure can never stop scoring (like the H2H pairing).
- **Admin page:** a small "Recent chat" list across all leagues, with a delete button. That's how admin deletes.
- **Organiser accounts** (admin, 27hufferdinea) can chat like anyone when they're in a league. Being hidden from the leaderboard doesn't hide them from chat (builder's call).
- **The Christmas reset** keeps chat history (builder's call: it's social, not scores). `supabase-season-reset.sql` leaves the new tables alone.

## Constraints
- SQL ships in a new `supabase-chat-1.sql`, safe to run twice, folded into `supabase-schema.sql`, following the definer, `search_path` and revoke/grant pattern.
- The site works before the SQL is run: no chat box, no errors.
- Vanilla JS in `index.html` and `admin.html`, as now, with no new libraries.
- Tests: SQL tests for access, limits, deletes and automatic posts; a browser test for the chat box.

## Left to the builder
- The exact blocked-word list and the link check.
- The chat layout within the current league page style.
- The wording of the automatic posts.
