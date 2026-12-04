---
title: The date on an entry (and dating one earlier)
category: Money spine
hesk: published 2026-12-03
as_of: 2026-12-03
---

# The date on an entry (and dating one earlier)

## As of

2026-12-03 — every posting function checks the day it is sent (`posting_day` in `sql/001_tenant.sql`). Evidence for an earlier day is a row in `posting_backdates`, written in the same database transaction as the entry. Proof: `sql/prove_backdate.sql`.

## In one sentence

An entry is dated today; only the owner can date one earlier, and only by saying why, and nobody can date one after today.

## When it happens

Any form with a date: Fix a mistake, Opening amounts, sales tax payment, bounced check, cash drop, store use, vendor memo, and sold but not rung up.

## What the books / screens do

- The date starts at today, and the calendar stops at today.
- Under the date is a box: **If this is dated before today, why? Only the owner can do this.**
- The owner who picks an earlier day and writes a reason posts the entry on that day. The reason, the owner and the day are kept, and cannot be changed.
- The reason covers that one entry, on that one day, at that moment. It never carries over to another entry.
- The store's own rules still date some entries themselves: a year close on the year's last day, a late fee on its fee date, a month's rent charge on the month's first day or the move-in day, and a void on the original's day. These need no reason.
- When the store's records are brought over from the old system, the load replays each day as it happened. Only the server's own maintenance login can do that; the website cannot.

## What is refused

- A day after today, for everyone: **An entry cannot be dated after today.**
- An earlier day from a cashier, manager or books login, or from the owner with no reason: **Only the owner can date an entry before today, with a reason.**
- A reason longer than 500 characters.

## How to check

As the owner, post a vendor memo dated yesterday with a reason: it posts on yesterday. As a manager, try the same: it is refused. As anyone, pick tomorrow: it is refused.

## Source

`docs/business-rules.md` — The store's date.

## Related

- Journal and posting key
- Reverse instead of edit
- Second-signature ceilings
