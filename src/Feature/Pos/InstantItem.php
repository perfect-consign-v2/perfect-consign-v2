<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Bootstrap\SaleCeiling;
use PerfectConsign\Feature\Inventory\InventoryStore;
use PerfectConsign\Feature\Inventory\ItemWriter;
use PerfectConsign\Feature\Mall\MallSettings;
use PerfectConsign\Feature\Vendor\VendorItemPlacement;

/** Instant inventory belongs to vendor malls. A consignment-only store does not offer it. */
final class InstantItem
{
    public const CONSIGNMENT_ONLY = 'Instant inventory is for vendor malls. Enter consigned items on the Inventory page.';

    public function __construct(
        private readonly ItemWriter $writer,
        private readonly InventoryStore $items,
        private readonly TicketStore $tickets,
        private readonly TicketLines $lines,
        private readonly SaleCeiling $ceiling,
        private readonly MallSettings $mall,
        private readonly VendorItemPlacement $placement,
    ) {
    }

    /**
     * The seller, description, price, and quantity are all required, checked in the order the
     * form shows them. The fields arrive trimmed: Request::field trims every posted field once,
     * so a field of only spaces reaches here blank.
     */
    public function add(string $session, string $today, InstantAdd $item): void
    {
        if ($this->mall->isConsignmentOnly()) {
            throw new \InvalidArgumentException(self::CONSIGNMENT_ONLY);
        }
        $vendorId = $item->vendorId;
        if (preg_match('/^[0-9a-fA-F-]{36}$/', $vendorId) !== 1) {
            throw new \InvalidArgumentException(
                $this->mall->getPartyLabel('Choose a vendor.', 'Choose a consignor.')
            );
        }
        $description = $item->description;
        if ($description === '') {
            throw new \InvalidArgumentException('Enter a description.');
        }
        $price = $item->price;
        if ($price === '') {
            throw new \InvalidArgumentException('Enter a price.');
        }
        $quantity = $item->quantity;
        if ($quantity === '') {
            throw new \InvalidArgumentException('Enter a quantity.');
        }
        $placement = $this->placement->forRegister($vendorId, $today);
        $saved = $this->writer->entry([
            'id' => '',
            'code' => $this->code(),
            'barcode' => $item->barcode,
            'description' => $description,
            'price' => $price,
            'quantity' => $quantity,
            'vendor_id' => $vendorId,
            'vendor_label' => '',
            'brand_id' => $item->brand->id,
            'brand_label' => $item->brand->label,
            'attributes' => $item->attributes,
            'store_take' => '',
            'intake_on' => $today,
            'expires_on' => '',
            'fill_expire' => '',
            'placement' => $placement,
            'tax_exempt' => '',
        ]);
        $this->items->add($saved, $today);
        $this->tickets->scan($session, $saved->code);
        $this->finish($session, $saved->code, $saved->sale->quantity, $item);
    }

    private function finish(string $session, string $code, int $quantity, InstantAdd $item): void
    {
        $cart = $this->tickets->cart($session);
        $lineNo = $this->lineNo($cart['lines'], $code);
        if ($quantity > 1) {
            $this->lines->quantity($cart['ticket_id'], $lineNo, $quantity);
        }
        $this->discount($session, $cart['ticket_id'], $lineNo, $item);
    }

    /**
     * @param list<array{line_no: int, item_id: string, code: string, description: string, vendor: string, vendor_id: string, price: int, quantity: int, commission: int, tax: int, discount: int, line_discount: int, line_discount_kind: string, line_discount_value: string}> $lines
     */
    private function lineNo(array $lines, string $code): int
    {
        $lineNo = 0;
        foreach ($lines as $line) {
            if ($line['code'] === $code) {
                $lineNo = $line['line_no'];
            }
        }
        if ($lineNo < 1) {
            throw new \InvalidArgumentException('That item is not on the ticket.');
        }

        return $lineNo;
    }

    private function discount(string $session, string $ticketId, int $lineNo, InstantAdd $item): void
    {
        $kind = strtolower($item->discount->kind);
        if ($kind === 'flat') {
            $kind = 'amount';
        }
        if ($kind !== 'percent' && $kind !== 'amount') {
            return;
        }
        if ($item->discount->value === '') {
            throw new \InvalidArgumentException('Enter a line discount.');
        }
        $posted = TicketAdjustment::discount('apply', $kind, $item->discount->value, 'other');
        if ($posted['kind'] === null) {
            return;
        }
        $this->ceiling->priced(
            $posted['kind'],
            $posted['value'],
            $item->override->user,
            $item->override->password,
            $session,
            function () use ($ticketId, $lineNo, $posted): void {
                $this->lines->discount($ticketId, $lineNo, $posted['kind'], $posted['value'], $posted['reason']);
            },
        );
    }

    private function code(): string
    {
        return 'i' . bin2hex(random_bytes(4));
    }
}
