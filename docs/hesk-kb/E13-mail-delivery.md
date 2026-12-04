---
title: When mail sends (web vs worker)
category: Platform notes
hesk: published 2026-12-03
as_of: 2026-12-03
---

# When mail sends (web vs worker)

## As of

2026-12-03 — a mail's words are erased once it is sent, stopped on purpose, or given up, so a consignor's sign-in link is not kept after it goes out. 2026-12-01 — stores no longer set up mail, and the Gmail choice is gone from Settings: every mail, the platform's and each store's, leaves one way, by a mail server or into a test file, and shows the store's name on store mail with replies going to the store. Before anything is sent, a test address, an address on the do-not-send list, and (off the live site) an address not on the dev recipient list are stopped and the reason is kept. Mail that fails for a passing reason is tried again on the waits in the mail rules and given up after 72 hours. 2026-11-30 — a mall password reset or sign-in email change falls back to the platform mailbox when the store has not set up mail, and the operator is told only when neither mailbox is set up. 2026-11-28 — A job is tried at most five times. When the worker stops during the fifth try, the job is given up after its fifteen-minute lease and shows with the given-up jobs. Mail counts as sent once the mail server accepts it, so a failed goodbye after that never sends it twice. Only a refused recipient marks Bounced; a refused sign-in (535) tries again. Site SMTP needs TLS 1.2 or newer, accented subjects arrive intact, and an address that is not a plain address is refused before sending. 2026-11-19 — Admin → Mail worker lists the open queue and jobs given up after five attempts, and warns when the worker heartbeat is older than two minutes. A worker pass emails the platform admin once for a job still open more than fifteen minutes past due, and once when a job is given up. 2026-11-18 — a refused send is logged with the SMTP status, the stage, and the server's reply. That reply is also in the operator notice.

## In one sentence

Some messages leave the moment the screen finishes; other store mail is filed first and leaves only when the mail worker runs.

## When it happens

An owner resets a password, a cashier emails a receipt, a consignor entry link is requested, the owner files a vendor letter, or nightly sale/digest/rent jobs enqueue mail.

## What the books / screens do

- **Immediate (web request):** mall password reset, sign-in email change, and receipt email (under the store's name); platform admin forgot-password and the signup link; platform operator notices for mail failure or HTTP 500. Mall `/forgot` keeps the same user success flash when a known account’s reset mail fails; operators still get that platform notice.
- **Filed, then worker:** the "Your store is ready" email after signup (platform mailbox), consignor magic link, owner vendor letter, sale notice, Sunday digest, rent reminder. The letter desk shows Waiting until the worker marks Sent or Bounced. The Sunday digest starts off until Building turns Weekly vendor letter on. When it is on, the digest and the rent reminder are plain text to the vendor’s own email: name, Payable, and Rent you owe. Sunday includes a vendor who owes nothing. The rent reminder waits for the rent-cycle day and skips a vendor who owes nothing. A sale notice that day is subject Sold today, with one line per tag sold. Saving money leaves the Sunday switch as it is.
- The store home page says when that store has work waiting to run. Another store’s queue, and mail that has already gone out, stay off that page.
- Admin → Mail worker shows whether `PC2_WORKER_PASSWORD` is set, whether the last `php bin/work.php` heartbeat is missing or older than two minutes, which way platform mail goes (smtp or file) or that it is not set up, each open job, jobs given up after five attempts, waiting outbox rows, and a pruneable run log. A worker pass emails the platform admin once when a job stays open more than fifteen minutes past due, and once when a job is given up. The host runs `php bin/work.php --forever`.
- Stores never set up mail. Every mail leaves through the platform transport: `PC2_MAIL_TRANSPORT` is `smtp` (a mail server, `PC2_SMTP_*`) or `file` (written to `PC2_MAIL_FILE`, never sent), from `PC2_MAIL_FROM`.
- Mail from a store shows the store's name as the sender and a reply goes to the store's email. A store with no email ends its mail with "To reach <store>, call <phone>." or "visit the store." Platform mail shows Perfect Consign.
- Before any mail is sent it is checked, in this order: a test address (`.test`, `.example`, `.invalid`, `.localhost`, example.com, example.net, example.org) is never sent; an address on the do-not-send list is never sent; and off the live site only addresses on the dev recipient list get mail. A stopped mail shows its reason in plain words ("test address, not sent", "on the do-not-send list, not sent", "not on the dev recipient list, not sent") and is never marked Sent. When `PC2_MAIL_FILE` is set, a copy is written there marked Not sent.
- An address the receiving mail server refuses joins the do-not-send list, and the mail is closed as "refused by the receiving mail server, not sent".
- Mail that fails for a passing reason (the server is down or says try later) is tried again after 1, 2, 5, 10, 15, and 30 minutes, then every hour. After 15 minutes of failing, the platform admin is told (the same notice at most once every fifteen minutes). 72 hours after it was written it is closed as "kept failing until the retry time ran out, not sent" and the platform admin is told. These times live in `platform.mail_rules`.
- Once a mail is sent, stopped on purpose, or given up, its words are erased, so a consignor's sign-in link is never kept after it goes out.
- A password reset that fails is never kept to try later, because a stored live link is a key someone could use; the person asks again. The email change confirm link is never kept either. A receipt and an email change notice have no live link, so they wait and are tried again.
- Operator notices (mail failure, HTTP 500) skip the three lists and go straight through the transport, so they still arrive when the database is down.
- A refused send is logged with the SMTP status, the stage, and the server's reply. The operator notice includes that reply.
- The same operator notice (same error from the same place) is emailed at most once every fifteen minutes; the next one says how many were held back. Every one is still in `var/log/app.log`.
- A job is claimed at most five times. A fifth try whose worker stopped is given up once its fifteen-minute lease runs out. A worker that lost its lease records nothing for that job.
- Mail is Sent once the server answers 250 to the message. A failed QUIT or a dropped line after that is only logged. Only a refused recipient (RCPT TO) marks the address Bounced; a refused sign-in or a lost connection leaves the job to try again.
- SMTP requires TLS 1.2 or newer. A non-ASCII subject is sent as RFC 2047 encoded words.

## What is refused

- A sender or recipient that is not a plain address (no spaces, quotes, angle brackets, or line breaks; a dotted domain; 200 characters at most).
- A subject that is not valid UTF-8.
- A store name with a line break in it as the sender name.
- Mail to a test address, to an address on the do-not-send list, or, off the live site, to an address not on the dev recipient list.

- Expecting filed store mail to leave without a worker pass.
- Looking for a mail setting in Settings: there is none.
- Expecting a test computer to mail a real address that is not on the dev recipient list.

## How to check

Request a password reset and confirm the message arrives without starting the worker. File a vendor letter and confirm Waiting until `php bin/work.php` runs. Open Admin → Mail worker and confirm the last run, whether that heartbeat is stale, the open jobs, and the Platform mail line. Run `php bin/mail-dev-recipient.php list` to see who gets mail off the live site. Run `sql/prove_mail_safety.sql` and `sql/prove_mail_retry.sql`.

## Source

`docs/business-rules.md` — Floor, sales, and checks; Platform admin. `README.md` — Application. `src/Shared/Mail/MailOutbox.php`, `src/Shared/Mail/MailSettings.php`, `src/Shared/Mail/SenderIdentity.php`, `src/Shared/Jobs/OutboundMailJob.php`. `sql/000_platform.sql` (`platform.mail_rules`, `platform.mail_refusal`).

## Related

- Platform admin portal
- Email sign-in finds the mall
- Self-serve store signup
- Vendor portal sees only one vendor
