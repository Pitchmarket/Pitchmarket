# Setting up payments (Pro and Ultimate)

This guide gets payments working in **test mode**, where everything uses fake money. At the end, you'll buy Pro with a fake card and watch it switch on.

- ⏱ It takes about **1 hour**.
- 🧪 **No real money moves.** Going live is a separate checklist at the very end, for later.
- ➡️ **Do the parts in order.** Later parts use things you copy in earlier ones.
- 🔒 **Never paste a secret** (anything starting `sk_` or `whsec_`) into a chat, an email, the site, admin or GitHub. Secrets only ever go into Supabase, in Part 8.

### What you'll need open
- Your Supabase dashboard: [supabase.com/dashboard](https://supabase.com/dashboard)
- Stripe: [stripe.com](https://stripe.com)
- The PitchMarket code on GitHub
- **A notepad**, for things you copy along the way:

| Write down | It looks like | You get it in |
|---|---|---|
| Pro monthly price ID | `price_...` | Part 3 |
| Pro yearly price ID | `price_...` | Part 3 |
| Ultimate monthly price ID | `price_...` | Part 3 |
| Ultimate yearly price ID | `price_...` | Part 3 |
| Pro monthly link | `https://buy.stripe.com/test_...` | Part 4 |
| Pro yearly link | `https://buy.stripe.com/test_...` | Part 4 |
| Ultimate monthly link | `https://buy.stripe.com/test_...` | Part 4 |
| Ultimate yearly link | `https://buy.stripe.com/test_...` | Part 4 |
| Customer portal link | `https://billing.stripe.com/p/login/test_...` | Part 5 |

These are all safe to write down. The two secrets in Part 8 aren't: copy those straight from Stripe into Supabase.

---

## Part 1: Check the database is ready (1 minute)

⚠️ **Don't run `supabase-pro-1.sql`.** It was already run when Pro and Ultimate first went in, and running it again now would undo later changes (the leaderboard and portfolio snapshots). This part only *checks*; it changes nothing.

1. Open [supabase.com/dashboard](https://supabase.com/dashboard).
2. Click the **PitchMarket** project.
3. In the left menu, click **SQL Editor**.
4. Click **New query**.
5. Paste this one line:
   ```
   select to_regclass('public.subscriptions') is not null as ready, payments_settings() ->> 'mode' as mode;
   ```
6. Click **Run**.

✅ **You should see** `ready` = `true` and `mode` = `test`. Move on to Part 2.

❌ If you get an error or `ready` = `false`, stop and ask for help before going further.

---

## Part 2: Make a Stripe account (5 minutes)

1. Go to [stripe.com](https://stripe.com).
2. Click **Sign up**, or **Sign in** if you already have an account.
3. Confirm your email when Stripe asks.
   - Stripe may ask for business or bank details. **Skip them for now.** They're only needed for real money.
4. Find the **Test mode** switch (it may be called **Sandbox**). It's at the top, next to your account name.
5. Turn it **on**.

✅ **You should see** an orange **Test mode** (or **Sandbox**) banner.

⚠️ **Keep test mode on for this whole guide.** If the orange banner ever disappears, turn it back on before carrying on.

---

## Part 3: Make the two plans and their four prices (10 minutes)

You're making 2 **products** (Pro and Ultimate). Each one gets 2 **prices** (monthly and yearly).

### Make Pro
1. In Stripe's left menu, click **Product catalog**.
2. Click **+ Add product** (or **Create product**).
3. Fill in:
   - **Name:** `Pro`
   - Choose **Recurring** (not One-off)
   - **Amount:** `1.99`
   - **Currency:** `USD`
   - **Billing period:** `Monthly`
4. Click **Add product** (or **Save product**).
5. You're now on Pro's page. Find the **Pricing** section.
6. Click **+ Add another price** (or **Add a price**).
7. Fill in:
   - **Recurring**
   - **Amount:** `20.00`
   - **Currency:** `USD`
   - **Billing period:** `Yearly`
8. Click **Add price**.

### Make Ultimate
9. Go back to **Product catalog** and click **+ Add product** again.
10. Same as above, but:
    - **Name:** `Ultimate`
    - Monthly price: `4.99` USD
    - Then add a yearly price: `50.00` USD

### Copy the four price IDs
11. Open the **Pro** product.
12. In its **Pricing** list, click the **monthly** price.
13. At the top right you'll see an ID starting `price_`. Click the copy button next to it.
14. Paste it in your notepad next to **Pro monthly price ID**.
15. Do the same for:
    - Pro yearly
    - Ultimate monthly
    - Ultimate yearly

✅ **You should see** 2 products in Product catalog (Pro and Ultimate), each with 2 prices, and 4 price IDs in your notepad.

⚠️ Price IDs start with `price_`. Don't copy the product ID, which starts with `prod_`.

---

## Part 4: Make the four checkout links (10 minutes)

These are the pages players go to when they click **Upgrade** on the site. You need one for each price.

### Make the first link (Pro monthly)
1. In Stripe's left menu, click **Payment Links**. If you can't see it, type "Payment Links" in the search bar at the top.
2. Click **+ New** (or **Create payment link**).
3. Under **Product**, pick **Pro**.
4. Pick its **$1.99 / month** price.
5. Leave the quantity at **1**. Leave "Let customers adjust quantity" **off**.
6. Click the **After payment** tab.
7. Choose **Don't show confirmation page** (it may say "Redirect customers to your website").
8. In the web address box, type: `https://pitchmarketgame.com/`
9. Click **Create link** (top right).
10. Copy the new link. It starts `https://buy.stripe.com/test_`.
11. Paste it in your notepad next to **Pro monthly link**.

### Make the other three
12. Repeat steps 2 to 11 for:
    - **Pro**, $20 / year → **Pro yearly link**
    - **Ultimate**, $4.99 / month → **Ultimate monthly link**
    - **Ultimate**, $50 / year → **Ultimate yearly link**

✅ **You should see** 4 links in your notepad, each starting `https://buy.stripe.com/test_`.

---

## Part 5: Let players manage their plan (10 minutes)

### The "Manage subscription" page
This is where players cancel, change their card, or switch between Pro and Ultimate.

1. In Stripe, click the **gear icon** (Settings) at the top right.
2. Under **Billing**, click **Customer portal**. (Or search "Customer portal".)
3. Under **Subscriptions**:
   - Turn **on** "Customers can cancel subscriptions".
   - Choose **Cancel at end of billing period**.
   - Turn **on** "Customers can switch plans".
   - Add **Pro** and **Ultimate** to the list, and make sure all 4 prices are ticked.
4. Under **Payment methods**, turn **on** "Customers can update payment methods".
5. Click **Save**.
6. Near the top of the same page, find **Login link**.
   - If there's an **Activate link** button, click it.
7. Copy the login link. It starts `https://billing.stripe.com/p/login/test_`.
8. Paste it in your notepad next to **Customer portal link**.

### When a card payment fails
9. Click the **gear icon** (Settings) again.
10. Under **Billing**, click **Subscriptions and emails**. (Or search "Manage failed payments".)
11. Under **Manage failed payments**, pick the **shortest** retry option (about 3 days).
12. Under **If all retries for a payment fail**, choose **Cancel the subscription**.
13. On the same page, turn **on** the email Stripe sends **before a subscription renews** (renewal reminders). The Terms promise players this reminder.
14. Click **Save**.

✅ **You should see** "Cancel the subscription" selected, and renewal reminders on.

---

## Part 6: Put the payment program on Supabase (10 minutes)

This is a small program called `stripe-webhook`. Stripe tells it whenever someone pays or cancels, and it updates the player's plan.

1. In Supabase's left menu, click **Edge Functions**.
2. Click **Deploy a new function**.
3. Click **Via Editor**.
4. Name it exactly: `stripe-webhook` (all lower case, with the dash).
5. The editor shows a file called `index.ts`. **Delete everything** in it.
6. On GitHub, open `supabase/functions/stripe-webhook/index.ts`.
7. Click the **Copy raw file** button (two squares, top right of the file).
8. Paste it into the Supabase editor.
9. In the editor's file list, click **+** (or **Add file**).
10. Name the new file exactly: `plan.js`
11. On GitHub, open `supabase/functions/stripe-webhook/plan.js`, copy it the same way, and paste it in.
12. Click **Deploy function** (bottom right). Wait until it says it's deployed.
13. Open the function's **Details** (or **Settings**) tab.
14. Find **Verify JWT** (or "Enforce JWT verification") and turn it **OFF**.
15. Click **Save**.

   *Why off?* Stripe isn't signed in to your site, so with this on, Supabase would turn Stripe away. The program checks Stripe's own signature instead, so it's still safe.

### Check it worked
16. Open this address in your browser:
    `https://ljpwxujlyqhlznasnhfk.supabase.co/functions/v1/stripe-webhook`

✅ **You should see** `Method not allowed`. That's correct.

❌ If you see something about "authorization" or "JWT", go back to step 14. Verify JWT is still on.

---

## Part 7: Tell Stripe where to send updates (5 minutes)

1. In Stripe (still in test mode), click **Developers**. It's at the bottom left, or the top right on some accounts.
2. Click **Webhooks**.
3. Click **+ Add endpoint** (or **+ Add destination**).
4. If it asks where events come from, choose **Your account**. Leave the API version as it is.
5. You'll see a list of events. Search for and tick **exactly these four**:
   - `checkout.session.completed`
   - `customer.subscription.created`
   - `customer.subscription.updated`
   - `customer.subscription.deleted`

   Then click **Continue**.
6. Next, choose **Webhook endpoint** as the destination type, then **Continue**. (Some accounts ask for the URL first and the events after. Just do both.)
7. In **Endpoint URL**, paste:
   `https://ljpwxujlyqhlznasnhfk.supabase.co/functions/v1/stripe-webhook`
   Then click **Create destination** (or **Add endpoint**).
8. On the page that opens, find **Signing secret** and click **Reveal**. It starts `whsec_`.
9. **Leave this tab open.** You'll copy it in the next part.

---

## Part 8: Give the program its six secrets (10 minutes)

1. In Supabase, click **Edge Functions**, then **Secrets**. (Or **Project Settings → Edge Functions**.)
2. Add each of the six below. For each one:
   - Type the **Name** exactly as shown, with capitals and underscores.
   - Paste the **Value**.
   - Click **Add** (or **Save**).

| Name (type exactly) | Value | Where to get it |
|---|---|---|
| `STRIPE_SECRET_KEY` | starts `sk_test_` | Stripe → **Developers** → **API keys** → **Secret key** → **Reveal test key**. Copy it straight in. |
| `STRIPE_WEBHOOK_SECRET` | starts `whsec_` | The tab you left open in Part 7. Copy it straight in. |
| `STRIPE_PRICE_PRO_MONTHLY` | starts `price_` | Notepad: Pro monthly price ID |
| `STRIPE_PRICE_PRO_YEARLY` | starts `price_` | Notepad: Pro yearly price ID |
| `STRIPE_PRICE_ULTIMATE_MONTHLY` | starts `price_` | Notepad: Ultimate monthly price ID |
| `STRIPE_PRICE_ULTIMATE_YEARLY` | starts `price_` | Notepad: Ultimate yearly price ID |

✅ **You should see** all six names in the list. Supabase hides the values, which is normal.

ℹ️ You may also see names like `SUPABASE_URL` already there. Supabase adds those itself, so **leave them alone**.

---

## Part 9: Put the links on the site (3 minutes)

1. Go to `https://pitchmarketgame.com/admin.html` and sign in as admin.
2. Click the **Plans & Payments** tab.
3. Under **Payments**, choose **Test**.
4. Paste your 4 checkout links from the notepad into the matching boxes:
   - **Pro monthly link**
   - **Pro yearly link**
   - **Ultimate monthly link**
   - **Ultimate yearly link**
5. Paste the portal link into **Customer portal link**.
6. Click **Save**.

✅ **You should see** "Saved ✓ — live now."

❌ If a box turns red, that link isn't complete. Copy it again from Stripe.

---

## Part 10: Test it with a fake card (5 minutes)

Use a **test player** account, not your admin account. Ideally use your own email address for it, because in test mode Stripe may only send emails to you.

### Buy Pro
1. Go to `https://pitchmarketgame.com/` and sign in as the test player.
2. Click **Go Pro** in the top menu.
3. Click **Upgrade to Pro** on the **$1.99 / month** card. Stripe's checkout opens.
4. Fill in:
   - **Card number:** `4242 4242 4242 4242`
   - **Expiry:** any future date, such as `12 / 34`
   - **CVC:** any 3 numbers, such as `123`
   - **Name and postcode:** anything
5. Click **Subscribe**. Stripe sends you back to the site.

✅ **You should see**, within a few seconds, the Pro card marked **Your plan** and a **Manage subscription** link. If not, refresh the page once.

### Check admin
6. In admin, go to **Plans & Payments** and click **↻ Refresh**.

✅ **You should see** the test player listed with **Pro**, from a subscription.

### Cancel
7. On the site, click **Manage subscription**. Stripe asks for the email and sends a sign-in link.
8. Open the link and click **Cancel plan** (or **Cancel subscription**). Confirm.

✅ **You should see** the player keep Pro until the end of the month they "paid" for, then go back to Free.

🎉 **Done!** Payments work in test mode.

---

## If something goes wrong

**The plan didn't switch on after paying:**
1. In Stripe, go to **Developers → Webhooks** and click your endpoint.
2. Look at the latest events. A red ❌ event shows the program's reply, which says what's wrong.
   - "missing ..." → a secret from Part 8 is missing or misspelt.
   - "Bad signature" → `STRIPE_WEBHOOK_SECRET` doesn't match. Copy it again from Part 7, step 8.

**The Manage subscription email never arrives:** in test mode, Stripe may only email addresses on your own Stripe account. You can cancel from Stripe instead: **Customers** → the player → the subscription → **Cancel subscription**.

---

## Giving someone a plan for free

Use this for prize winners, testers or friends:
1. Go to admin → **Plans & Payments** → **Give a plan**.
2. Enter the player's email.
3. Pick **Pro** or **Ultimate**.
4. Optionally add an end date and a note.
5. Click **Give plan**.

To take it away, click **Revoke** next to the player. This never touches a paid subscription.

---

## Refunding someone

The refund policy promises a full refund within 14 days of a first payment. To give one:
1. In Stripe, go to **Customers** and click the player.
2. Click their subscription.
3. Click **Cancel subscription**.
4. Choose **Immediately**.
5. Tick **Refund last payment** (full).
6. Confirm.

⚠️ **Don't refund from the Payments page on its own.** That gives the money back but leaves the plan running, and it renews next month.

---

## Going live with real money (later)

⚠️ **When you switch admin to Live, test purchases stop counting.** Test players lose their test Pro at that moment.

### Before you start
- [ ] Read the **Terms**, **Privacy** and **Refunds** pages on the site and check they match your Stripe settings.
- [ ] Add **who runs PitchMarket** (a name or business name, and a contact address such as a PO box) to the Terms. Buyers in the UK and EU expect to see who the seller is.
- [ ] Make sure the Stripe account is a **US** account (country: United States) with a US bank account, so payouts are in dollars with no conversion fee.
- [ ] Decide whose name the Stripe account is in. Stripe needs the account holder to be **18 or over**.

### Steps
1. **Activate Stripe.** Turn test mode **off**. Follow Stripe's **Activate payments** steps: your details, ID and a bank account for payouts.
2. **With test mode off, make everything again**, exactly as in the parts above:
   - Part 3: the 2 products and 4 prices. Write down the new price IDs.
   - Part 4: the 4 checkout links. Live links start `https://buy.stripe.com/` with no `test_`.
   - Part 5: the customer portal settings and its login link, plus the failed-payment settings and renewal reminders.
   - Part 7: the webhook (same address, same 4 events). Its new signing secret starts `whsec_`.
3. **Replace all six secrets in Supabase** (Part 8) with the live ones:
   - the live secret key, which starts `sk_live_`
   - the live webhook's signing secret
   - the 4 live price IDs

   To replace a secret, edit it, or delete it and add it again with the same name.
4. **Turn off the test webhook:**
   - Switch Stripe back to test mode.
   - Go to **Developers → Webhooks** and click the old endpoint.
   - Click **Delete** (or **Disable**).
   - Switch test mode off again.
5. **In admin:**
   - Go to **Plans & Payments**.
   - Paste the 4 live links and the live portal link over the test ones.
   - Choose **Live**.
   - Click **Save**.
6. **Test with a real card:**
   - Buy Pro monthly and check it switches on.
   - Refund yourself, following **Refunding someone** above.

ℹ️ The program on Supabase doesn't change for live. There's nothing to redeploy.
