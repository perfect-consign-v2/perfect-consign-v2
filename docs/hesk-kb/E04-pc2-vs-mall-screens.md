---
title: What PC2 is today vs full mall screens
category: Platform notes
hesk: published 2026-12-03
as_of: 2026-12-03
---

# What PC2 is today vs full mall screens

## As of

2026-11-20 — The signed-in mall header shows the date and time on the left, in the mall time zone from Building, and the seconds keep moving while the page stays open.

## In one sentence

PC2 is V.2 Perfect Consign: the ledger and the mall screens in one product; PLAN’s old “database only” line is historical — the repo now has mall screens and an HTTP edge.

## When it happens

Reading `docs/PLAN.md`, working in `C:\laragon\www\perfect-consign`, or comparing to PC1 (`curser-pos-*`) or EMP.

## What the books / screens do

- **PC2 / perfect-consign:** Proven ledger facts plus register, inventory, rent, payouts, vendor portal, email sign-in at `/`, and platform admin. Say **PC2** in plans.
- **HTTP edge:** Public origin, trusted proxies, Secure cookies — see Public origin, proxies, and Secure cookies / `docs/http-edge.md`.
- **Business rules doc:** mall product behavior the system enforces.
- Customers see Perfect Consign (or the mall brand).
- Isolation: do not share ports/volumes/DBs with emp, double-entry, or other malls accidentally.
- **Live platform screens:** email-only sign-in at `/`, public `/signup` (admin-gated), Admin → Mail worker / App log / Signup / Create store.
- Required fields show a red asterisk after the label.
- The signed-in mall header shows the date and time on the left, in the mall time zone from Building. The seconds keep moving while the page stays open.
- **Not shipping yet** (do not operate from those Hesk seeds as live): military tax customer path, promo codes.

## What is refused

Copying emp-pos payout patterns that recompute and rewrite history. Mixing the Perfect Consign database with EMP volumes.

## How to check

Read PLAN for kernel invariants; read business-rules for mall behavior; confirm which surface you are operating (CLI proof vs UI).

## Source

`docs/PLAN.md` — PC2 database scope and decisions. `docs/business-rules.md` — mall rules.

## Related

- Public origin, proxies, and Secure cookies
- Email sign-in finds the mall
- What is a journal and a posting key
- Export journals (QBO / Xero) at a high level
