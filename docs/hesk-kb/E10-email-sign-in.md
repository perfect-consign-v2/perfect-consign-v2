---
title: Email sign-in finds the mall
category: Platform notes
hesk: pending
as_of: 2026-12-01
---

# Email sign-in finds the mall

## As of

2026-12-01 — reset and email change mail from the platform mailbox shows the store's name and replies go to the store. A reset that fails is not kept to try later; the person asks again. The notice to the old address waits and is tried again when the mail server is down. 2026-11-30 — a store that has not set up mail still gets password reset and sign-in email change emails: they come from the platform mailbox. 2026-11-28 — a new sign-in email is confirmed by a link mailed to it while signed in; the old address is told. 2026-11-19 — a form whose session check fails shows Try again, Sign in, and Open your store when the session already belongs to a store. 2026-11-12 — local demo owners on `dev` / `mall` / `shop` can Reset Test Data (type `RESET`) when `STALL_ALLOW_TENANT_RESET=1`; forgot-password success flash when reset mail fails still notifies operators.

## In one sentence

Sign in only at `/` with email and password; the platform directory resolves which mall and username to open.

## When it happens

An owner, manager, cashier, books login, or vendor opens the site root, or uses Forgot password at `/forgot` with their sign-in email. Old `/{slug}/login` and `/{slug}/forgot` bookmarks redirect to `/` and `/forgot`. Bare `/{slug}` redirects to `/` (or the role home when already signed in for that mall).

## What the books / screens do

- `platform.sign_in_directory` holds one row per owner or staff account that has a sign-in email.
- Email is unique across the whole platform (lowercased). Owner and staff share that uniqueness.
- Saving an owner or staff email updates the directory through triggers (`052` / `053`).
- The account menu Change password screen updates the password first, then asks for a new sign-in email. A new sign-in email is not saved when it is typed. The Change password screen takes the new address and the current password (counted like a sign-in try), refuses an address another sign-in holds or the one already in use, and mails a 30-minute link to the new address, plus a notice to the address in use now, through the store's mailbox, or through the platform mailbox when the store has not set up mail. Mail from the platform mailbox shows the store's name, and a reply goes to the store's email. When the mail server is down, the notice to the address in use now waits and is tried again; the link is never kept to try later. Only when neither mailbox is set up is the change refused ("Mail is not set up yet, so a new sign-in email cannot be confirmed."). The link works only while signed in as the account that asked; opening it shows a Use this email button and changes nothing, so a mail scanner cannot spend it. Pressing the button saves the address, ends the link, signs that account out everywhere, and is audited as `email.change` (the request is `email.change_request`). A newer request ends the older link. Requests live in `platform.email_changes` (only a SHA-256 of the token), which is append-only like password resets. The mall company email is not a password-reset fallback.
- Typing the current password there counts as a sign-in try: wrong ones count toward the same lock, and a locked account is refused there too.
- A new password or a new sign-in email ends every open reset link for that person.
- Wrong password and unknown email show the same message. Five failures in fifteen minutes for the same email and client address lock that pair. Forty failures from one client address across any emails lock that address. Twenty failures for the same email from any addresses lock the email. Older failure rows are pruned when a new failure is recorded. Mall username and platform admin failure rows prune the same way.
- `/forgot` looks up the email and, when found, sends the reset email in that request through the mall mailbox in Settings, or through the platform mailbox when the store has not set up mail yet; the success message is always the same whether the email is known or not (anti-enumeration). When the email is known and neither mailbox is set up, or delivery fails, the user still sees that same success flash; operators get a platform notice so the failure is not silent. A reset email that fails is never kept to try later, because a stored live link is a key someone could use; the person asks again.
- A form whose session check fails shows Try again (a fresh copy of that page) and Sign in. When the session already belongs to a store, the same page also links to that store.

## What is refused

- A second account claiming an email already in the directory.
- Sign-in while the failure lock is active.
- An owner and a staff member with the same sign-in name in one store (case ignored): "That sign-in name is already used."
- Empty or malformed emails in the directory.
- Tenant slugs `admin`, `forgot`, `signup`, and `assets`.

## How to check

Plant an owner with `STALL_OWNER_EMAIL`, open `/`, sign in with that email. Open `/{slug}/login` and confirm it redirects to `/`. Try the same email on another mall’s staff — refused. Run `sql/prove_sign_in_directory.sql`. After wiping local `mall` or `shop`, confirm `php bin/ensure-demo-logins.php` restores sign-in for `STALL_OWNER_EMAIL` and `desk@cedar-consign.test` (or `STALL_SHOP_OWNER_EMAIL`) with `STALL_OWNER_PASSWORD`. With `STALL_ALLOW_TENANT_RESET=1`, confirm Reset Test Data appears for the owner on `/shop` (and `/mall` / `/dev`) and reseeds that store’s sample books.

## Source

`docs/business-rules.md` — Sign-in. `sql/000_platform.sql`, `sql/001_tenant.sql`, `sql/prove_sign_in_directory.sql`. `src/Bootstrap/EmailSignIn.php`. `src/Feature/Dev/DemoLoginEnsure.php`. `bin/ensure-demo-logins.php`.

## Related

- Platform admin portal
- Self-serve store signup
- When mail sends (web vs worker)
- Public origin, proxies, TLS, and page script policy
