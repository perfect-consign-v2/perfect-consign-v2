---
title: Pay vs credit-only vs hold
category: Payouts and settlement
hesk: published 2026-12-01
as_of: 2026-11-29
---

# Pay vs credit-only vs hold

## As of

2026-11-28 — The payout mode saves with the vendor edit, on the same activity row, and an unknown mode is refused. A vendor on store credit only sees it read-only on the portal and cannot switch to check or hold.

2026-10-25

## In one sentence

A vendor is pay, credit only, or hold — only pay vendors are included in a payout run; credit-only rent is handled at the desk.

## When it happens

Editing vendor payout standing, building a payout run, or collecting rent.

## What the books / screens do

- **Pay** — included in the run (settlement / checks as applicable).
- **Credit only** and **hold** — left out of a run.
- Rent for a credit-only vendor is paid at the desk (not taken through the run the same way).
- An owner sets the mode on the vendor edit. It saves with the rest of that edit and shows on its activity row.
- On the portal a vendor chooses check or hold. Store credit only is set by the store and shows there read-only.

## What is refused

- Expecting credit-only or hold vendors to appear on a normal pay run.
- A payout mode other than pay, credit only, or hold.
- A credit-only vendor choosing check or hold on the portal ("store credit only is set by the store").

## How to check

Build a run: only pay vendors listed. Credit-only vendor’s rent can still be collected at the register/desk.

## Source

`docs/business-rules.md` — Payouts. `src/Feature/Party/PayoutMode.php`, `src/Feature/Party/PartyStore.php`, `src/Feature/Vendor/VendorPortal.php`, `stall_vendor_prefer` in `sql/001_tenant.sql`.

## Related

- Settlement vs check / drawer / safe disbursement
- What blocks making a vendor Inactive
