---
title: Ticket vs sale journal
category: Sales and register
hesk: published 2026-12-01
as_of: 2026-11-27
---

# Ticket vs sale journal

## As of

2026-11-27 — Instant Add and the desk list only Active sellers; a vendor who has left is refused ("Mary Smith has left the store. Choose another vendor."), and a scanned piece of theirs is refused with "Please set it aside and give it to the manager." 2026-11-26 — Instant Add needs the vendor or consignor, a description, a price, and a quantity (starts at 1). A field of only spaces counts as blank. Incomplete MISSING lines are gone. 2026-11-18 — Instant Add keeps a typed name that was not added on the form. The Add button stays available for that name and for a different new name. Saving again repeats the refusal until the name is added. 2026-11-10 — Emailing a receipt keeps the success/failure flash (receipt posts are not register-swapped).

## In one sentence

A ticket is the open cart on a register shift; it becomes a sale journal only when Pay/Complete posts.

## When it happens

Scanning items, changing prices, parking, layaway deposits, and finally paying.

## What the books / screens do

- One open ticket per shift. Scanning an item already on the ticket adds one.
- Sold price can change until pay. Pay posts the sale and freezes the ticket.
- Discard removes a ticket only before pay. Close is refused while an open ticket remains.
- Receipt is that same ticket for later lookup, return, or void.
- Email receipt (and other receipt posts) use a full page round-trip so the flash “Receipt emailed.” (or the failure line) is not eaten by the register swap.
- Instant Add follows the inventory name lists. A typed brand, color, category, size, condition, or department that was not added is refused. That refusal stays on the form, and the Add button stays available for that name and for a different new name. Saving again repeats the refusal until the name is added.

## What is refused

- Instant Add for a vendor who has left ("Mary Smith has left the store. Choose another vendor."), and scanning one of their pieces ("This piece belongs to Mary Smith, who has left the store. Please set it aside and give it to the manager.").
- Instant Add with a blank vendor or consignor, description, price, or quantity (spaces alone count as blank), or a quantity that is not a whole number of at least 1. The form stays open with what was typed, and nothing goes on the ticket.
- Posting without completing pay when tenders do not cover the amount due (except layaway deposit path).
- Holding more units across open/parked/layaway tickets than on hand — flash: There aren't that many left.

## How to check

Build a ticket: no journal yet. Pay: one sale journal with posting key; ticket frozen on the receipt.

## Source

`docs/business-rules.md` — Sales.

## Related

- Tenders and never use payable or tax as the plug
- Void vs return
- Park / recall / layaway
