# The test database

A second, free Supabase project with a copy of the game, for trying things
out without touching real players. It has the real clubs, prices, charts and
site text, but no players, leagues, trades or bets until you make them.

- **Live site:** https://pitchmarketgame.com (as normal)
- **Test copy:** https://pitchmarketgame.com/?backend=test and
  https://pitchmarketgame.com/admin.html?backend=test

That browser tab stays on the test copy until you close it or click
**Back to the live site** in the yellow bar. While you're on the test copy,
a yellow **TEST DATABASE** bar shows at the top and the tab's title starts
with "TEST". A page opened on your own computer (localhost) always uses the
test copy unless its address has `?backend=live`.

The test copy has no automatic price updates, emails or payments: those only
run on the live site. Change prices by hand in the test admin page.

## Setting it up (once, about 10 minutes)

### 1. Create the project

1. Go to https://supabase.com/dashboard and click **New project**.
2. Name it `pitchmarket-test`, pick any region, and make up a database
   password (keep it somewhere safe; you won't need it here).
3. Wait for it to finish setting up (a minute or two).

### 2. Build the database

1. In the new project, open **SQL Editor**, then **New query**.
2. Open https://github.com/Pitchmarket/Pitchmarket/blob/main/supabase-schema.sql,
   click the **Copy raw file** button (two overlapping squares, top right of
   the file), paste it into the editor and click **Run**. It should finish with
   "Success. No rows returned".

### 3. Copy the clubs and prices

1. Click **New query** again.
2. Open https://github.com/Pitchmarket/Pitchmarket/blob/data-backups/restore.sql
   (last night's backup), copy the raw file the same way, paste it and click
   **Run**. It's a big file, so give it a few seconds.
   It also copies the live site's season start, so portfolio history and
   achievements work.

### 4. Make sign-up instant

1. Go to **Authentication**, then **Sign In / Providers**, then **Email**.
2. Turn **off** "Confirm email" and click **Save**. Test accounts can then
   sign in straight away, with made-up emails.
3. Leave the bot check (Attack Protection, CAPTCHA) **off** in this project.

### 5. Send Claude the two public values

1. Go to **Project Settings**, then **Data API**, and copy the **Project URL**
   (it looks like `https://abcdefgh.supabase.co`).
2. Go to **Project Settings**, then **API Keys**, and copy the
   **Publishable key** (it starts `sb_publishable_`).
3. Send both in the chat. They are meant to be public.

**Never send the Secret key (`sb_secret_`), the `service_role` key or the
database password.** They stay in Supabase.

Claude then adds them to the `test` line of the CONFIG block in
`index.html` and `admin.html`.

### 6. Make yourself admin on the test copy

Open https://pitchmarketgame.com/?backend=test, click **Sign in**, then
create an account with the email `pitchmarketadmin@gmail.com` and any
password. Because "Confirm email" is off, no email is sent. That account is
admin on the test copy only (the test admin page is
https://pitchmarketgame.com/admin.html?backend=test).

## Refreshing the copy

To bring the test copy's prices up to date, repeat step 3 (the restore adds
new clubs and overwrites prices; it never deletes).

To start test players afresh (balances back to 2,000, holdings, trades,
bets and portfolio history cleared; accounts, leagues and chat stay), run
`supabase-season-reset.sql` **in the test project's SQL Editor**. Check the
project name at the top of the dashboard says `pitchmarket-test` first. To
remove test accounts, delete them in **Authentication**, then **Users**.

## Emails on the test copy

The test project can't send emails to made-up addresses, so "Forgot
password?" won't work there: just make another test account. No weekly
emails, price-alert emails or payments run on the test copy.

## After a database change

When a new `supabase-*.sql` file ships, run it on the test copy first, try it
there, then run it on the live project.
