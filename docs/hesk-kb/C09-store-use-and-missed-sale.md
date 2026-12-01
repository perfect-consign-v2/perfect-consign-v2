---
title: Store use and sold but not rung up
category: Sales and register
hesk: published 2026-12-01
as_of: 2026-11-28
---

# Store use and sold but not rung up

## As of

2026-11-28

## In one sentence

Store use buys a consigned piece for the business; **Sold but not rung up** pays the vendor their share when the customer paid for a tagged piece the cashier never rang. Lost, stolen or damaged pieces are the vendor's loss, not the store's.

## When it happens

Mall takes goods for its own use, or the store made a register mistake: a customer paid for a piece and it was not rung up.

## What the books / screens do

- **Store use:** own journal. Expense the agreed price; credit that vendor’s payable. On-hand quantity falls. No drawer cash. Not a customer sale.
- **Sold but not rung up** (owner only): type the piece's tag, the price the customer paid, and what happened. Press **Find the piece** to see the piece, its vendor and their share, then **Pay the vendor for this piece**. The vendor's share is added to what the store owes them, the store books it as its own cost, and the piece leaves the count.
- **Lost, stolen or damaged:** this is never paid by the store. Open the item and lower its count with "Lost or stolen" or "Damaged". No money moves.

## What is refused

Treating either path as a normal tendered sale on the open ticket, or posting store use as cash out of the drawer. For Sold but not rung up: a piece with no tag, a store piece, a piece already sold or paid this way, a piece no longer counted (for example, one marked Lost or stolen), no note, or anyone but the owner.

## How to check

Store use: vendor payable up, cash unchanged, quantity down. Sold but not rung up: vendor payable up by their share, the piece's count down by one; the entry reads "Sold but not rung up".

## Source

`docs/business-rules.md` — Store use and missed sale (Sold but not rung up). `sql/prove_store_use.sql`, `sql/prove_missed_sale.sql`.

## Related

- Ticket vs sale journal
- Booth piece vs consigned vs store stock
- Return / donate / buy into store stock
