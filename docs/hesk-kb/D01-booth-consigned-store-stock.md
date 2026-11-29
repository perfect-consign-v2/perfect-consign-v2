---
title: Booth piece vs consigned vs store stock
category: Inventory
hesk: published 2026-11-29
as_of: 2026-11-28
---

# Booth piece vs consigned vs store stock

## As of

2026-11-28 — Staff add and edit a store piece on the item form. The vendor and store take fields hide for a store piece, and its photo shows to staff.

2026-10-25

## In one sentence

Every item sits in a booth, on consignment, or in store stock — those modes decide vendor link, expiry, and how a sale posts.

## When it happens

Intake and sale of inventory.

## What the books / screens do

- Booth and consigned pieces name a vendor; store pieces do not.
- Booth: needs rent on + open assignment; does not expire; sale owes the vendor.
- Consigned: needs consignment on; may expire; sale owes the vendor.
- Store: needs store stock on; no store-take override; sale credits store sales for full net, no vendor payable; cost (if present) posts COGS and relieves inventory.
- The staff item form offers Store when store stock is on. Choosing it hides the vendor and store take fields. Its photo shows to staff; a vendor sees only their own pieces' photos.

## What is refused

- Intake that violates the matching switch / assignment rules.
- A store piece that names a vendor.

## How to check

Sell one of each type: booth/consigned → vendor payable; store → store sales only.

## Source

`docs/business-rules.md` — Vendors (item placement); Inventory.

## Related

- Booth / consignment / store-stock switches
- Expire + markdown schedule
- Return / donate / buy into store stock
