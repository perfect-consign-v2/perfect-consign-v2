---
title: Store email going only to the owner (while moving from PC1)
category: Platform notes
hesk: pending
as_of: 2026-12-04
---

# Store email going only to the owner (while moving from PC1)

## As of

2026-12-04 — the rule lives in `platform.mail_owner_only` and the one mail check `platform.mail_refusal` (`sql/000_platform.sql`). Stopped mail is kept in `platform.mail_held`. Proof: `sql/prove_mail_owner_only.sql`.

## In one sentence

While a store is moving from PC1, its email goes only to the owner; email to vendors, customers and anyone else is stopped and listed under Settings → Mail.

## When it happens

Perfect Consign turns it on for a store whose records are being brought over from PC1, so a rehearsal never emails real vendors or shoppers.

## What the books / screens do

- Settings → **Mail** says who gets the store's email.
- While the rule is on: "For now, this store's email goes only to you." Every email to anyone else is listed under **Email that was not sent**, newest first, with when, who it was for, and what it was about.
- The words of a stopped email are never kept.
- Email to the owner's own sign-in address goes out as usual.
- Perfect Consign turns the rule off when the owner says vendors and customers may get email.

## What is refused

- Any store email to an address that is not the owner's, while the rule is on.
- The owner cannot turn the rule off from the store; Perfect Consign does it.

## How to check

With the rule on, the vendor letter or weekly sales email for a vendor appears under Email that was not sent and does not arrive. A receipt emailed to the owner's own address arrives.

## Source

`docs/business-rules.md` — Moving a store from PC1 (the cutover).

## Related

- Mail delivery
- Platform admin
