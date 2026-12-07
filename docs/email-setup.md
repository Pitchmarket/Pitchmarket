# Setting up the weekly emails

This guide switches on PitchMarket's two weekly emails:

- the **Monday recap**, from 07:00 UK time: how each player's week went;
- the **Thursday preview**, from 18:00 UK time (with a Friday morning catch-up): their clubs' weekend games.

They only go to players who said yes and have confirmed their email address. Every email has an unsubscribe link.

**Already done.** You don't need to repeat these:

- You have a **Resend** account, and `pitchmarketgame.com` is verified in it.
- Resend already sends Supabase's password-reset emails.
- `support@pitchmarketgame.com` forwards to your Gmail, so replies to the emails reach you.

What's left takes about 30 minutes. Do the steps in order. The site and admin keep working at every step: nothing is sent until step 6, apart from the test in step 5.

**Words used in this guide**

- **Resend**: the company that delivers the emails.
- **GitHub Actions**: the robot on GitHub that already updates prices. It also sends the emails, on a timer.
- **Supabase**: the database behind the site. You already use its SQL Editor.
- **Edge Function**: a small program that runs on Supabase. The new one is called `email-link`: it does the unsubscribing. The **Unsubscribe** link in an email opens a small box on pitchmarketgame.com, and its button asks `email-link` to unsubscribe the player. Mail apps' own unsubscribe button (Gmail's, for example) goes to `email-link` directly.
- **Secret**: a password-like value that lets two systems trust each other. Never paste one into a chat, an email, the site, admin, or a file in GitHub. Secrets only go into the secret boxes this guide points to.

**Already set up? Part 2 (the new voice).** If emails were working before this update, do these three things and skip the rest of this guide:

1. **Run `supabase-emails-2.sql` once**, the same way as step 1 below (SQL Editor → New query → paste all of it → **Run**). It adds the achievements box to the Monday recap. Running it twice does no harm, and the emails keep working until you do; they just have no achievements box.
2. **Nothing to add on GitHub.** The emails now use the AI that already prices matches: the same `GEMINI_API_KEY` secret. There's no new secret.
3. **Send yourself a test** (step 5) to see the new wording.

See [What's new in part 2](#whats-new-in-part-2) for what changed.

---

## Step 1: Update the database

1. Open [supabase.com/dashboard](https://supabase.com/dashboard) and pick the PitchMarket project.
2. In the left sidebar click **SQL Editor**, then **New query**.
3. In GitHub, open `supabase-emails-1.sql`, copy all of it, and paste it into the query box.
4. Click **Run**.
5. **You should see** "Success. No rows returned". Running it a second time does no harm.
6. Do the same with `supabase-emails-2.sql` (a new query, paste all of it, **Run**). It adds the achievements box to the Monday recap.

After this, admin has an **Emails** tab, and the site starts asking signed-in players once whether they want the emails. Nothing is sent yet: emails start **switched off**.

## Step 2: Make two secrets

You need two secret values. Make both now; you'll paste them in steps 3 and 4.

**The Resend API key** (lets GitHub send emails through your Resend account):

1. Sign in to [resend.com](https://resend.com).
2. In the left sidebar click **API Keys**, then **Create API Key**.
3. **Name:** `github`
4. **Permission:** **Sending access** (not Full access).
5. **Domain:** `pitchmarketgame.com` (or All domains, if that's the only choice).
6. Click **Add** (or **Create**).
7. **You should see** a key starting `re_`. Resend shows it **only once**. Leave this tab open until you've pasted it into GitHub in step 3. If you lose it, delete the key and make a new one.

**The email link secret** (signs the unsubscribe links, so nobody can forge one):

This is a long random password that you make up. Nobody types it, so make it long.

1. Open a password manager's password generator (1Password, Bitwarden, Dashlane, or similar; Bitwarden's is free).
2. Set it to **at least 40 characters**, **letters and digits only** (turn symbols off: they're easy to lose when copying).
3. Generate it, and save it in the password manager as `PitchMarket EMAIL_LINK_SECRET`.

You'll paste this same value in two places: GitHub (step 3) and Supabase (step 4). Both must be exactly the same.

Don't change it later unless you have to: unsubscribe links in emails already sent would stop working.

## Step 3: Give GitHub the two secrets

1. On GitHub, open the PitchMarket repository.
2. Click **Settings** (top of the repo page), then in the left sidebar **Secrets and variables → Actions**.
3. Click **New repository secret** and add each of these, one at a time. Type the **Name** exactly as shown (capitals and underscores), paste the value into **Secret**, then click **Add secret**.

| Name | Value |
|---|---|
| `RESEND_API_KEY` | The Resend key from step 2 (starts `re_`) |
| `EMAIL_LINK_SECRET` | The long random value from step 2 |

4. **You should see** both names in the list, next to the ones already there (`SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` and the price updater's). GitHub hides the values. Leave the others alone: the emails use `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` too.

## Step 4: Put the unsubscribe function on Supabase

This puts the `email-link` program on Supabase. It does the unsubscribing, both for the **Unsubscribe** box on the site and for mail apps' own unsubscribe button.

1. In the Supabase dashboard, click **Edge Functions** in the left sidebar.
2. Click **Deploy a new function**, then **Via Editor**.
3. Set the function name to exactly `email-link` (lower case, with the dash). The name is part of the unsubscribe link's address, so it must match.
4. The editor opens with one file, `index.ts`. Delete everything in it. In GitHub, open `supabase/functions/email-link/index.ts`, click the **Copy raw file** button (two overlapping squares, top right of the file), and paste it into the editor.
5. Add a second file: click **+** (or **Add file**) in the editor's file list, and name it exactly `handler.js`. In GitHub, open `supabase/functions/email-link/handler.js`, copy it the same way, and paste it in.
6. Add a third file the same way, named exactly `email-token.js`, from `supabase/functions/email-link/email-token.js`.
7. Click **Deploy function** (bottom right). Wait until it says it's deployed.
8. Open the function's **Details** (or **Settings**) tab. Find **Verify JWT** (also called **Enforce JWT verification**) and turn it **OFF**, then save.
   *Why:* with it on, Supabase only lets in visitors who are signed in to the site. A player unsubscribing from their email often isn't, and a mail app never is, so they'd be turned away. The function checks each link's own signature instead, so turning this off is safe.
9. Now the secret. Go to **Edge Functions → Secrets** (or **Project Settings → Edge Functions**). Add:
   - **Name:** `EMAIL_LINK_SECRET`
   - **Value:** the same long random value you gave GitHub in step 3.

   Click **Add** (or **Save**).
10. **Check it's there:** open this address in your browser:
    `https://ljpwxujlyqhlznasnhfk.supabase.co/functions/v1/email-link`
    **You should see** one line of text: `{"ok":false,"error":"invalid"}`. That's correct: the address has no link code on the end, so the link isn't valid. (It's meant for the site to read, not people, so it isn't a page.)
    - If it says `{"ok":false,"error":"server"}` instead, the function can't find its secret: check the name `EMAIL_LINK_SECRET` in step 9 (capitals, underscores), then reload the page after a minute.
    - If you see a message about a missing authorization header or an invalid JWT, Verify JWT is still on (step 8).
    - If you see "Requested function was not found" (or a 404), the function's name isn't exactly `email-link` (step 3), or it hasn't finished deploying.

## Step 5: Send a test email to yourself

A test goes to one address only, whatever the day or time, even while emails are switched off. It must be the email address of a player account (the one you sign in to the site with), so the email has real things to say.

The emails workflow appears on GitHub's Actions tab once this update is on the `main` branch.

1. On GitHub, click the **Actions** tab of the repository.
2. In the left list click **Send PitchMarket emails**.
3. Click **Run workflow** (right side, above the list of runs). A small form opens:
   - **Branch:** `main`
   - **Which email:** `recap` (the Monday one) or `preview` (the Thursday one)
   - **test_to** (the box that says "Send one test email to this player address only..."): your own player email address.
4. Click the green **Run workflow** button.
5. After a few seconds a new run appears. Wait for it to finish (about a minute). **You should see** a green tick. Click the run, then **send**, then the **Send** step: the last line says `Done (test recap): 1 sent, 0 skipped, 0 failed; 1 with AI wording, 0 plain.` (If it says `0 with AI wording, 1 plain`, the email went with the plain wording; the reason is in brackets after it.)
6. **You should see** the email in your inbox within a couple of minutes, from `PitchMarket <no-reply@pitchmarketgame.com>`, with a subject starting `[Test]`. If it isn't there, look in your spam folder.
7. **Check the unsubscribe link:** at the bottom of the email, click **Unsubscribe**. **You should see** pitchmarketgame.com open with a small box asking "Unsubscribe from the Monday recap?" (or the Thursday preview) and an **Unsubscribe** button. That's all you need to check. (The box is part of this update, so it only appears once the update is live on the site, that is, on the `main` branch.)
   You don't have to click the button. If you do, the box says "You're unsubscribed from ..." and you're unsubscribed from that email for real; to switch it back on, sign in to the site and use **Email settings** (the link in the box, or `https://pitchmarketgame.com/#email-settings`).
8. Optionally, run it again with the other email (`preview` or `recap`) to see that one too.

Your test also shows in admin → **Emails**, under **Last 10 runs**, marked Test.

## Step 6: Switch the emails on

1. Open the admin page, `https://pitchmarketgame.com/admin.html`, and sign in as admin.
2. Click the **Emails** tab.
3. Under **Settings**, tick **Send the weekly emails**.
4. Leave **Daily limit** at `100` and **Kept free for password resets** at `20`, unless you've changed your Resend plan (see below).
5. Click **Save**.
6. **You should see** "Saved ✓ — emails are on." next to the button.

That's it. The next Monday recap goes out from 07:00 UK time, and the next Thursday preview from 18:00 UK time (with a Friday morning catch-up). Players who haven't said yes, or haven't confirmed their email address, get nothing. Players with nothing worth saying that week are skipped.

**To stop all emails at any time**, untick **Send the weekly emails** and click **Save**. Nothing more is sent until you tick it again. Tests still work while it's off.

---

## What's new in part 2

- **A friendlier voice.** An AI writes each email's subject line and first couple of sentences, like a mate in the group chat: a bit of banter and light rivalry, never mocking, and kind when someone's having a bad week. No swearing, no pressure to buy or sell, nothing about real money.
- **It can't make things up.** Every AI line is checked before it's used. If it uses a number that isn't in the player's own data, adds a link, runs too long, or the AI is down, that email uses the plain wording instead. The email always goes either way.
- **No new secret.** It uses the same `GEMINI_API_KEY` GitHub secret as the price updater. The AI sees each player's numbers, club and league names, and a rival's display name where a line mentions one, but never an email address.
- **Hourly sending.** GitHub often runs timed jobs late, sometimes by hours, or skips them. So the job now runs every hour (at 17 minutes past) through each send window: the recap on Monday 07:00–20:59, the preview on Thursday 18:00–23:59 and again on Friday 07:00–13:59 UK time. Nobody gets the same email twice: once a player has had this week's email, later runs skip them. Runs outside those times do nothing.
- **Achievements in the recap.** The recap shows the badges, challenges and achievement coins from the week before (after `supabase-emails-2.sql`). The job brings each player's achievements up to date just before writing their recap.
- **Turning the AI off for one run.** Actions → **Send PitchMarket emails** → **Run workflow**, and tick **no_ai**. That run uses the plain wording only. Scheduled runs always try the AI.
- **In the GitHub log** (Actions → the run → **Send**), the last line says how many emails had AI wording and how many plain, and why (for example `ai_off` means there was no AI key, `ai_down` that the AI didn't answer).

## Using the Emails tab

- **The numbers at the top:** how many players get each email, how many players have answered the question (out of everyone), and how many emails went out today.
- **Site news for the next Monday recap:** a short note shown in the recap under "News". It's in every recap until you change or clear it, so clear it once it's old.
- **Daily limit and kept free:** Resend's free plan sends at most 100 emails a day, and that includes password resets. The weekly emails stop 20 short (the "kept free" number), so password resets always get through. Players past the limit miss that week's recap; a preview they miss on Thursday goes in the Friday catch-up, if there's room then.
- **The warning "More than 80 players get the Monday recap":** time to upgrade Resend. On a paid plan, set **Daily limit** to the plan's daily allowance and click **Save**. Both numbers must be whole numbers, and the kept-free number must be less than the daily limit.
- **The warning "The last run skipped N players because of the daily limit":** those players missed that email. Upgrade Resend and raise **Daily limit** as above (or raise it if your plan already allows more).
- **Last 10 runs:** each time the emails ran, with how many were sent, skipped and failed, and why. "Still running, or didn't finish" on an old run means it stopped partway (for example, GitHub cancelled it). Nobody gets the same email twice in a week, even when a run is repeated.

## If something goes wrong

**No email arrives (the test, or the weekly ones).**
- Look at the run on GitHub: **Actions → Send PitchMarket emails**, click the run, then the **Send** step. The last lines say what happened. (This log is public, so it only shows counts. Which players failed, and why, is in admin → **Emails → Last 10 runs**.)
  - "No player has that email address": use the email of a player account in `test_to`.
  - "Missing ..." naming `RESEND_API_KEY` or `EMAIL_LINK_SECRET`: that GitHub secret is missing or its name is misspelt (step 3).
  - "Resend 401" or "Resend 403": the Resend key is wrong or was deleted. Make a new one (step 2) and replace the GitHub secret (step 3: click the secret's name, then **Update secret**).
  - "Emails are switched off in admin": the weekly run did nothing because emails are off (step 6). Tests aren't affected.
  - "Outside the send window": a run outside the send times; that's normal, and the next run in the window sends.
  - "Nothing to send": everyone who wants this week's email already has it (or nobody has said yes yet).
  - A player who signed up but never clicked the confirmation link in Supabase's sign-up email gets nothing, and can't be used for a test, until they confirm.
- Look in Resend: **Emails** (or **Logs**) in the left sidebar lists every email Resend was asked to send, and whether it was delivered, bounced or marked as spam.
- Check your spam folder.

**The unsubscribe box says "Something went wrong".**
Open the check address from step 4 (step 10) and see what it says:
- `{"ok":false,"error":"server"}`: the `email-link` function has no `EMAIL_LINK_SECRET`. Add it (step 4, step 9), with exactly the same value as the GitHub secret.
- a message about authorization or a JWT: Verify JWT is still on for the `email-link` function (step 4, step 8).
- "Requested function was not found": the function isn't deployed, or isn't named exactly `email-link` (step 4).
- `{"ok":false,"error":"invalid"}`: the function is fine; try the box again in a minute (it may have been a network blip). If it keeps failing, email support with the time it happened.

**The unsubscribe box says "This link isn't valid".**
The two `EMAIL_LINK_SECRET` values are different: the one in GitHub (step 3) and the one in Supabase (step 4). Copy the value from your password manager into both again, then send a new test (step 5). Links in emails sent before the fix stay invalid.

**Clicking Unsubscribe in the email opens the site, but no box appears.**
The site update isn't live yet: it appears once this update is on the `main` branch and GitHub Pages has rebuilt (a few minutes).

**Admin's Emails tab says "Run supabase-emails-1.sql to turn on emails."**
Step 1 hasn't been done (or didn't finish). Run it again.
