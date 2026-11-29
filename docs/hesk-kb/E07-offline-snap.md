---
title: Offline register snap
category: Platform notes
hesk: published 2026-11-29
as_of: 2026-11-28
---

# Offline register snap

## As of

2026-11-28 — a snap is held only for an all-cash sale when the connection drops; sync posts only from the session that minted it, only while its ticket is open with no other tender, and rounds cash to the store's cash step. Minted snaps carry line, store, and mall-sale discounts; snap tax must match the minted row.

## In one sentence

When the connection drops during an all-cash sale, the register holds a server-minted snap of each line and posts it when the connection is back; commission comes from the rule engine.

## When it happens

A register that was offline syncs captured sales to the server.

## What the books / screens do

- Mints waiting snaps when the pay form is built for a payable open ticket (price, quantity, discounts, tax including waiver/exempt); the browser only keeps posting keys.
- The browser holds snaps only when the connection dropped and every tender is cash. A refusal, a sign-in page, or an expired form is shown to the cashier and nothing is held.
- The held queue is kept per store. A snap leaves it only when the server posted it or recorded a refusal.
- Posts those frozen figures with an open shift / open quantity. Cash is net of discounts plus tax, rounded to the store's cash step with the rounding on its own line.
- When the ticket is paid at the till, parked, or laid away, its waiting snaps are gone.
- Register cards show Unsynced snaps and Refused snaps as that same cash total (not unit price alone).
- Commission uses the rule engine.
- `journal_no` stays empty until the post commits.

## What is refused

- Client-chosen price or tax (snaps are minted on the server; there is no snap upload route).
- A snap from another register session.
- A snap whose ticket was paid, parked, laid away, discarded, or changed, or whose ticket holds another tender or a deposit.
- Tax that does not match the minted snap (or the mall rate / authorized waiver/exempt zero).
- Duplicate snap / posting key.
- Closed period, missing item, closed drawer.
- Second register taking the last unit.
- Poster insert of free-form snap money; rewriting or deleting a posted snap.

## How to check

Open pay on a discounted ticket: waiting snaps carry discount minors. Sync: sale journal matches online net. Zero-tax insert on a priced snap posting key: refused. Waiver ticket mint: tax 0 on the journal.

## Source

`docs/business-rules.md` — Vendor portal and offline sync. `sql/prove_offline_sync.sql`, `sql/prove_snap_discounts.sql`. `RegisterStore::snapTotal`.

## Related

- Commission rules win by specificity
- Open shift required; Z-tape and over/short
