# Privacy policy and age line

_10 Dec 2026. The owner agreed: 13 or over ("13 is good"), a draft written by Claude ("okay write it"); the owner does the ICO self-assessment. Anything marked "(builder's call)" was decided by the builder (Claude)._

- **Why:** share links bring in strangers, and reviewers flagged both as missing for launch.
- **Privacy page:** a fourth info page, `#privacy`, alongside About, Rules and Risk. It is opened from a footer "Privacy" link, and its text can be edited in admin. It is a plain-English draft of what the site really collects, who receives it (Supabase, Resend, Stripe, Gemini/Claude, Google Fonts, jsDelivr), what others see, storage, retention, rights, ICO complaints, and that deleting an account is done by email. It is not legal advice.
- **Age:** a required tickbox at sign-up, "I'm 13 or over and I've read the Privacy policy". The account saves `age_13_plus: true`. The Rules page adds that under-18s need a parent's or guardian's OK to buy a plan.
- **Saved settings (builder's call):** footer links and pages saved in admin before this change get the Privacy link and page added automatically, so the policy is never missing.
- **Approaches:**
  - Checked on the page, chosen: sign-up goes straight to Supabase Auth.
  - A server-side auth hook was rejected: it needs dashboard setup, for no real gain, since the box is self-declared either way.
- **Non-goals:** age verification, a delete-account button, a cookie banner (there are no tracking cookies).
