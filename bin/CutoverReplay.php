<?php

declare(strict_types=1);

use PerfectConsign\Feature\Register\DenominationCount;
use PerfectConsign\Ledger\PostedLines;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * Replays every PC1 event from the first moment after the cut through the
 * last day of the plan, in the order PC1 recorded them, each in its own load
 * day (CutoverDays): drawers opened and closed, items added and picked up,
 * sales with their tenders, the one void, rent taken at the desk, late fees,
 * and the payout. Each goes through PC2's own desk, so each is checked as
 * the desk checks it. A refusal stops the load and names the event.
 */
final class CutoverReplay
{
    private const ORDER = ['charge' => -1, 'open' => 0, 'item' => 1, 'sale' => 2, 'void' => 3, 'rent' => 4, 'late' => 5, 'payout' => 6, 'pickup' => 7, 'close' => 8, 'waive' => 9];

    private readonly string $zone;

    private readonly DateTimeImmutable $from;

    private readonly DateTimeImmutable $until;

    /** @var array<string, string> PC1 drawer session id => PC2 drawer session id */
    private array $sessions = [];

    /** @var array<string, string> PC1 sale id => PC2 journal id */
    private array $sales = [];

    /** @var array<string, list<array<string, mixed>>> PC1 sale id => its lines */
    private array $lines = [];

    /** @var array<string, list<array<string, mixed>>> PC1 sale id => its payments */
    private array $payments = [];

    /** @var array<string, list<array{0: DateTimeImmutable, 1: int}>> PC1 item id => when and how many sold (sales that stood) */
    private array $soldUnits = [];

    public function __construct(
        private readonly CutoverSnapshot $copy,
        private readonly CutoverPlan $plan,
        private readonly CutoverBuild $build,
        private readonly CutoverKeys $keys,
        private readonly CutoverReport $report,
    ) {
        $this->zone = $build->zone();
        $this->from = $build->cutEnd();
        $this->until = $plan->throughEnd($this->zone);
        foreach ($copy->rows('sale_items') as $line) {
            $this->lines[CutoverRow::text($line, 'sale_id', 'a PC1 sale line')][] = $line;
        }
        $stood = [];
        foreach ($copy->rows('sales') as $sale) {
            if (($sale['status'] ?? null) === 'completed') {
                $stood[CutoverRow::text($sale, 'sale_id', 'a PC1 sale')] = CutoverRow::moment($sale, 'created_at') ?? throw new RuntimeException('a PC1 sale has no date');
            }
        }
        foreach ($copy->rows('sale_items') as $line) {
            $sale = CutoverRow::text($line, 'sale_id', 'a PC1 sale line');
            // A line with no item sold a gift certificate.
            if (isset($stood[$sale]) && CutoverRow::optionalText($line, 'item_id') !== null) {
                $this->soldUnits[CutoverRow::text($line, 'item_id', 'a PC1 sale line')][] = [
                    $stood[$sale],
                    CutoverRow::integer($line, 'quantity', 'a PC1 sale line') - CutoverRow::integer($line, 'returned_quantity', 'a PC1 sale line'),
                ];
            }
        }
        foreach ($copy->rows('payments') as $payment) {
            $sale = CutoverRow::optionalText($payment, 'sale_id');
            if ($sale !== null) {
                $this->payments[$sale][] = $payment;
            }
        }
    }

    public function replay(CutoverDays $days, CutoverDesk $desk): void
    {
        $events = $this->events();
        $count = count($events);
        for ($at = 0; $at < $count; $at++) {
            [$when, , $kind, $row] = $events[$at];
            $day = CutoverRow::day($when, $this->zone);
            $label = 'PC1 ' . $kind . ' ' . $this->name($kind, $row) . ' at ' . $when->setTimezone(new DateTimeZone($this->zone))->format('H:i');
            if ($kind === 'item') {
                // Items that came in one after another on one day, with nothing
                // else between them, go in together: one load day, one statement.
                $arrived = [$row];
                while ($at + 1 < $count && $events[$at + 1][2] === 'item' && CutoverRow::day($events[$at + 1][0], $this->zone) === $day) {
                    $arrived[] = $events[++$at][3];
                }
                $label .= count($arrived) > 1 ? ' and the ' . (count($arrived) - 1) . ' added after it that day' : '';
                $days->on($day, $label, function () use ($days, $desk, $arrived, $day): void {
                    $this->items($desk, $arrived, $day);
                    $this->keys->flush($days);
                });
                continue;
            }
            $days->on($day, $label, function () use ($days, $desk, $kind, $row, $day): void {
                match ($kind) {
                    'open' => $this->open($desk, $row),
                    'close' => $this->close($desk, $row, $day),
                    'sale' => $this->sale($desk, $row, $day),
                    'void' => $this->void($desk, $row, $day),
                    'rent' => $this->rent($desk, $row, $day),
                    'late' => $this->late($desk, $day),
                    'waive' => $this->waive($desk, $row, $day),
                    'charge' => $this->charge($desk, $day),
                    'payout' => $this->payout($desk, $day),
                    'pickup' => $this->pickup($desk, $row),
                    default => throw new LogicException('unknown event ' . $kind),
                };
                $this->keys->flush($days);
            });
        }
    }

    /**
     * @return list<array{0: DateTimeImmutable, 1: int, 2: string, 3: array<string, mixed>}>
     */
    private function events(): array
    {
        $events = [];
        foreach ($this->copy->rows('register_sessions') as $session) {
            $this->event($events, CutoverRow::moment($session, 'opened_at'), 'open', $session);
            $this->event($events, CutoverRow::moment($session, 'closed_at'), 'close', $session);
        }
        foreach ($this->copy->rows('items') as $item) {
            $this->event($events, CutoverRow::moment($item, 'created_at'), 'item', $item);
            if (($item['status'] ?? null) === 'picked_up') {
                $this->event($events, CutoverRow::moment($item, 'updated_at'), 'pickup', $item);
            }
        }
        foreach ($this->copy->rows('sales') as $sale) {
            $this->event($events, CutoverRow::moment($sale, 'created_at'), 'sale', $sale);
            if (($sale['status'] ?? null) === 'voided') {
                $this->event($events, CutoverRow::moment($sale, 'updated_at'), 'void', $sale);
            }
        }
        foreach ($this->copy->rows('booth_rent_receipts') as $receipt) {
            if (($receipt['status'] ?? null) === 'completed') {
                $this->event($events, CutoverRow::moment($receipt, 'created_at'), 'rent', $receipt);
            }
        }
        $lateDays = [];
        foreach ($this->copy->rows('booth_rent_late_fees') as $fee) {
            $at = CutoverRow::moment($fee, 'created_at');
            if ($at !== null && !isset($lateDays[CutoverRow::day($at, $this->zone)])) {
                $lateDays[CutoverRow::day($at, $this->zone)] = true;
                $this->event($events, $at, 'late', $fee);
            }
            // A late fee charged after the cut that the store waived in PC1 is
            // waived in PC2 on the same day, with PC1's note, through PC2's own
            // waive. (One from before the cut is part of the opening's rent owed.)
            if ($at !== null && $at >= $this->from) {
                $this->event($events, CutoverRow::moment($fee, 'waived_at'), 'waive', $fee);
            }
        }
        foreach ($this->copy->rows('payout_runs') as $run) {
            $count = 0;
            foreach ($this->copy->rows('payouts') as $payout) {
                $count += ($payout['payout_run_id'] ?? null) === $run['payout_run_id'] ? 1 : 0;
            }
            if ($count > 1) {
                $this->event($events, CutoverRow::moment($run, 'created_at'), 'payout', $run);
            } elseif ($count === 1) {
                $at = CutoverRow::moment($run, 'created_at');
                if ($at !== null && $at >= $this->from && $at < $this->until) {
                    $this->report->note('Payouts', 'PC1 paid one vendor by itself on ' . CutoverRow::day($at, $this->zone) . ' (run ' . (CutoverRow::optionalText($run, 'payout_run_id') ?? '?') . '); PC2 pays that vendor in its monthly payout.');
                }
            }
        }
        // The first day of each rent month, the store charges every stay's rent
        // (the rent page's Charge), as PC1 charged it at the start of the month.
        $month = $this->from;
        while ($month < $this->until) {
            $events[] = [$month, self::ORDER['charge'], 'charge', []];
            $month = $month->modify('first day of next month');
        }
        usort($events, static fn (array $a, array $b): int => [$a[0], $a[1]] <=> [$b[0], $b[1]]);

        return $events;
    }

    /**
     * @param list<array{0: DateTimeImmutable, 1: int, 2: string, 3: array<string, mixed>}> $events
     * @param array<string, mixed> $row
     */
    private function event(array &$events, ?DateTimeImmutable $at, string $kind, array $row): void
    {
        if ($at !== null && $at >= $this->from && $at < $this->until) {
            $events[] = [$at, self::ORDER[$kind], $kind, $row];
        }
    }

    /**
     * @param array<string, mixed> $row
     */
    private function name(string $kind, array $row): string
    {
        $name = match ($kind) {
            'sale', 'void' => $row['sale_number'] ?? null,
            'item', 'pickup' => $row['sku'] ?? null,
            'open', 'close' => isset($row['session_number']) ? 'drawer ' . (is_int($row['session_number']) ? (string) $row['session_number'] : '?') : null,
            'rent' => isset($row['receipt_number']) ? 'rent receipt ' . (is_int($row['receipt_number']) ? (string) $row['receipt_number'] : '?') : null,
            'payout' => $row['payout_run_id'] ?? null,
            'waive' => isset($row['booth_rent_late_fee_id']) ? 'late fee ' . (is_string($row['booth_rent_late_fee_id']) ? $row['booth_rent_late_fee_id'] : '?') . ' waived' : null,
            default => 'late fees',
        };

        return is_string($name) ? $name : '';
    }

    /**
     * @param array<string, mixed> $session
     */
    private function open(CutoverDesk $desk, array $session): void
    {
        $pc1 = CutoverRow::text($session, 'register_session_id', 'a PC1 drawer');
        $register = $this->build->registers[CutoverRow::text($session, 'register_id', 'PC1 drawer ' . $pc1)] ?? throw new RuntimeException('PC1 drawer ' . $pc1 . ' names an unknown register');
        $float = CutoverRow::cents($session, 'opening_cash', 'PC1 drawer ' . $pc1);
        $counts = $this->counts($session['opening_cash_counts'] ?? null, $float);
        $this->sessions[$pc1] = $desk->drawers->open($register, 'Owner', $counts, $float);
        $this->keys->add('register_sessions', $pc1, 'register_sessions', $this->sessions[$pc1]);
    }

    /**
     * @param array<string, mixed> $session
     */
    private function close(CutoverDesk $desk, array $session, string $day): void
    {
        $pc1 = CutoverRow::text($session, 'register_session_id', 'a PC1 drawer');
        if (!isset($this->sessions[$pc1])) {
            throw new RuntimeException('PC1 drawer ' . $pc1 . ' closes in the replay but opened before the cut');
        }
        $register = $this->build->registers[CutoverRow::text($session, 'register_id', 'PC1 drawer ' . $pc1)];
        $cash = CutoverRow::cents($session, 'closing_cash', 'PC1 drawer ' . $pc1);
        $card = isset($session['tender_card']) ? CutoverRow::cents($session, 'tender_card', 'PC1 drawer ' . $pc1) : 0;
        $checks = isset($session['tender_check']) ? CutoverRow::cents($session, 'tender_check', 'PC1 drawer ' . $pc1) : 0;
        $desk->drawers->close($register, $this->counts($session['closing_cash_counts'] ?? null, $cash), $cash, $card, $checks, true, $day);
    }

    /**
     * PC1's bill and coin counts in PC2's form (cents => how many). Counts
     * that do not add up to PC1's own total are refused.
     *
     * @return array<int, int>
     */
    private function counts(mixed $counts, int $total): array
    {
        if (!is_array($counts)) {
            return DenominationCount::forAmount($total);
        }
        $bills = is_array($counts['bills'] ?? null) ? $counts['bills'] : [];
        $coins = is_array($counts['coins'] ?? null) ? $counts['coins'] : [];
        $form = [];
        foreach (['100' => 10000, '50' => 5000, '20' => 2000, '10' => 1000, '5' => 500, '1' => 100] as $bill => $cents) {
            $form[$cents] = is_int($bills[$bill] ?? null) ? $bills[$bill] : 0;
        }
        foreach (['quarter' => 25, 'dime' => 10, 'nickel' => 5, 'penny' => 1] as $coin => $cents) {
            $form[$cents] = is_int($coins[$coin] ?? null) ? $coins[$coin] : 0;
        }
        if (DenominationCount::total($form) !== $total) {
            throw new RuntimeException('PC1 counted bills and coins that do not add up to its own total');
        }

        return $form;
    }

    /**
     * Items added after the cut, each with the units it had then: what PC1
     * has now plus what has sold since.
     *
     * @param list<array<string, mixed>> $arrived
     */
    private function items(CutoverDesk $desk, array $arrived, string $day): void
    {
        $maker = new CutoverItems($desk, $this->build, $this->report);
        $pending = [];
        foreach ($arrived as $item) {
            $id = CutoverRow::text($item, 'item_id', 'a PC1 item');
            $added = CutoverRow::moment($item, 'created_at') ?? throw new RuntimeException('a PC1 item has no date');
            $sold = 0;
            foreach ($this->soldUnits[$id] ?? [] as [$at, $units]) {
                $sold += $at >= $added ? $units : 0;
            }
            $quantity = CutoverItems::onHandNow($item, $this->until) + $sold;
            if ($quantity < 1) {
                $this->report->count('Items not on hand', 'PC1 items added after the cut that had nothing on hand when added');
                continue;
            }
            $pending[$id] = $maker->values($item, $quantity, $this->plan->storeConsignor, $day);
        }
        if ($pending === []) {
            return;
        }
        foreach (array_combine(array_keys($pending), $maker->insertMany(array_values($pending))) as $id => $made) {
            $this->build->items[$id] = $made;
            $this->keys->add('items', $id, 'items', $made);
        }
    }

    /**
     * @param array<string, mixed> $item
     */
    private function pickup(CutoverDesk $desk, array $item): void
    {
        $id = $this->build->items[CutoverRow::text($item, 'item_id', 'a PC1 item')] ?? null;
        if ($id === null) {
            return;
        }
        $desk->statements->bound(
            "SELECT change_item_quantity(item.id, 0, reason.id, 'staff', 'Owner', NULL)
             FROM items AS item CROSS JOIN quantity_reasons AS reason
             WHERE item.id = ?::uuid AND item.quantity > 0 AND reason.code = 'took_home'",
            [$id]
        );
    }

    /**
     * One PC1 sale, rung up at PC2's register: each line scanned, at PC1's
     * price, count and discount; the tax waived where PC1 waived it; the
     * customer or the vendor named; then paid with PC1's tenders.
     *
     * @param array<string, mixed> $sale
     */
    private function sale(CutoverDesk $desk, array $sale, string $day): void
    {
        $saleId = CutoverRow::text($sale, 'sale_id', 'a PC1 sale');
        $number = CutoverRow::text($sale, 'sale_number', 'PC1 sale ' . $saleId);
        $payments = $this->payments[$saleId] ?? [];
        foreach ($payments as $payment) {
            if (($payment['method'] ?? null) === 'store_absorbed') {
                $this->missed($desk, $sale, $day);

                return;
            }
        }
        $session = $this->sessions[CutoverRow::text($sale, 'register_session_id', 'PC1 sale ' . $number)] ?? throw new RuntimeException('PC1 sale ' . $number . ' was rung on a drawer that is not open');
        $standing = [];
        foreach ($this->lines[$saleId] ?? [] as $line) {
            $pc1Item = CutoverRow::optionalText($line, 'item_id') ?? throw new RuntimeException('PC1 sale ' . $number . ' sells a gift certificate, which the load does not replay yet');
            $item = $this->build->items[$pc1Item] ?? throw new RuntimeException('PC1 sale ' . $number . ' sells an item that is not on hand in PC2');
            $barcode = $desk->statements->bound('SELECT barcode FROM items WHERE id = ?::uuid', [$item]);
            $desk->tickets->scan($session, RowValue::string($barcode[0]['barcode'] ?? null));
            $rung = $this->rung($desk, $session, $item) ?? throw new RuntimeException('PC1 sale ' . $number . ': the item did not ring up');
            $lineNo = $rung['line_no'];
            $unit = CutoverRow::cents($line, 'unit_price', 'PC1 sale ' . $number);
            $units = CutoverRow::integer($line, 'quantity', 'PC1 sale ' . $number);
            $discount = CutoverRow::cents($line, 'discount_amount', 'PC1 sale ' . $number);
            if ($units > 1) {
                $desk->lines->quantity($rung['ticket_id'], $lineNo, $units);
            }
            if ($rung['price'] !== $unit) {
                $desk->tickets->price($session, $lineNo, $unit);
            }
            $this->rateAtSale($desk, $session, $item, $lineNo, $line, $number);
            if ($discount > 0) {
                $ticket = $rung['ticket_id'];
                $desk->ceiling->priced('amount', $discount, '', '', $session, static function () use ($desk, $ticket, $lineNo, $discount): void {
                    $desk->lines->discount($ticket, $lineNo, 'amount', $discount, 'other');
                });
            }
            $standing[] = $lineNo;
        }
        $cart = $desk->tickets->cart($session);
        if (CutoverRow::flag($sale, 'tax_exempt', 'PC1 sale ' . $number) || CutoverRow::flag($sale, 'military_exempt', 'PC1 sale ' . $number)) {
            $desk->tickets->waive($session, CutoverRow::flag($sale, 'military_exempt', 'PC1 sale ' . $number) ? 'other' : 'resale');
            $cart = $desk->tickets->cart($session);
        }
        $customer = CutoverRow::optionalText($sale, 'customer_party_id');
        $party = $customer === null ? null : ($this->build->parties[$customer] ?? throw new RuntimeException('PC1 sale ' . $number . ' names a customer who was not brought over'));
        // PC1 names the vendor as the customer when a vendor buys with their own
        // balance; PC2 names them as the buyer (the vendor draw) instead.
        if ($party !== null && !$desk->identity->hasActiveRole($party, \PerfectConsign\Feature\Party\PartyRoleType::CUSTOMER)) {
            if (!$this->paidFromVendorBalance($saleId)) {
                throw new RuntimeException('PC1 sale ' . $number . ' names a customer who is not a customer in PC2');
            }
            $party = null;
        }
        if ($party !== null) {
            $desk->statements->change(
                'UPDATE tickets SET customer_party_id = ?::uuid WHERE id = ?::uuid AND status = ?',
                [$party, $cart['ticket_id'], 'open']
            );
        }
        $journal = $desk->poster->pay($session, $day, $desk->tickets->cart($session), $this->tender($desk, $sale, $number, $cart), null);
        $this->sales[$saleId] = $journal;
        $this->keys->add('sales', $saleId, 'journals', $journal);
        $pc2Total = $cart['due'];
        $pc1Total = CutoverRow::cents($sale, 'total', 'PC1 sale ' . $number);
        if ($pc2Total !== $pc1Total) {
            $this->report->note('Sale totals', 'PC1 sale ' . $number . ' came to ' . CutoverReport::money($pc1Total) . ' in PC1 and ' . CutoverReport::money($pc2Total) . ' in PC2.');
        }
    }

    /**
     * The store's take on an item when PC1 sold it. The copy holds today's
     * rates; where the PC1 line shows a different whole-percent take than
     * today's (more than a rounding cent apart), the rate was changed after
     * the sale, so the item carries PC1's rate at the time.
     *
     * @param array<string, mixed> $line
     */
    private function rateAtSale(CutoverDesk $desk, string $session, string $item, int $lineNo, array $line, string $number): void
    {
        $net = CutoverRow::cents($line, 'unit_price', 'PC1 sale ' . $number) * CutoverRow::integer($line, 'quantity', 'PC1 sale ' . $number)
            - CutoverRow::cents($line, 'discount_amount', 'PC1 sale ' . $number);
        $taken = CutoverRow::cents($line, 'store_share', 'PC1 sale ' . $number);
        if ($net < 1) {
            return;
        }
        $shown = $this->rung($desk, $session, $item);
        if ($shown === null || $shown['line_no'] !== $lineNo || $shown['placement'] === 'store' || abs($shown['commission'] - $taken) <= 1) {
            return;
        }
        $percent = (int) round($taken * 100 / $net);
        $bps = $percent * 100;
        if ($bps < 0 || $bps > 10000 || abs(intdiv($net * $bps + 5000, 10000) - $taken) > 1) {
            throw new RuntimeException('PC1 sale ' . $number . ' took a store share PC2 cannot explain by a whole-percent rate');
        }
        $desk->statements->change('UPDATE items SET commission_bps = ? WHERE id = ?::uuid', [$bps, $item]);
        $desk->pricing->recheck($shown['ticket_id']);
        $this->report->count('Rates at sale', 'items whose store take today differs from what PC1 took when they sold in November; PC2 sold them at PC1\'s rate then');
    }

    /**
     * The open sale's line for one item, as the register prices it
     * (ticket_quote), read in one statement: the rebuild reads it after every
     * scan, and the full cart is many statements.
     *
     * @return array{ticket_id: string, line_no: int, price: int, commission: int, placement: string}|null
     */
    private function rung(CutoverDesk $desk, string $session, string $item): ?array
    {
        $rows = $desk->statements->bound(
            "SELECT ticket.id::text AS ticket_id, quote.line_no, quote.price_minor, quote.commission_minor, piece.placement
             FROM tickets AS ticket
             CROSS JOIN LATERAL ticket_quote(ticket.id) AS quote
             JOIN items AS piece ON piece.id = quote.item_id
             WHERE ticket.session_id = ?::uuid AND ticket.status = 'open' AND quote.item_id = ?::uuid
             ORDER BY quote.line_no DESC
             LIMIT 1",
            [$session, $item]
        );
        $row = $rows[0] ?? null;
        if (!is_array($row)) {
            return null;
        }

        return [
            'ticket_id' => RowValue::string($row['ticket_id'] ?? null),
            'line_no' => RowValue::integer($row['line_no'] ?? null),
            'price' => RowValue::integer($row['price_minor'] ?? null),
            'commission' => RowValue::integer($row['commission_minor'] ?? null),
            'placement' => RowValue::string($row['placement'] ?? null),
        ];
    }

    private function paidFromVendorBalance(string $saleId): bool
    {
        foreach ($this->payments[$saleId] ?? [] as $payment) {
            if (($payment['method'] ?? null) === 'consignor_balance') {
                return true;
            }
        }

        return false;
    }

    /**
     * PC1's tenders for a sale. Card, check, gift certificate and the
     * vendor's own balance carry PC1's amounts; cash is what is left of PC2's
     * amount due. Where PC2's total differs from PC1's and there is no cash,
     * the first tender takes the difference, and the report says so.
     *
     * @param array<string, mixed> $sale
     * @param array{ticket_id: string, due: int} $cart
     * @return array{lines: list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>, sum: int, check: ?string, cash: int}
     */
    private function tender(CutoverDesk $desk, array $sale, string $number, array $cart): array
    {
        $saleId = CutoverRow::text($sale, 'sale_id', 'a PC1 sale');
        $lines = [];
        $nonCash = 0;
        $cash = false;
        $check = null;
        foreach ($this->payments[$saleId] ?? [] as $payment) {
            if (($payment['status'] ?? null) !== 'completed' || ($payment['refund_of_id'] ?? null) !== null) {
                continue;
            }
            $method = $payment['method'] ?? null;
            $amount = CutoverRow::cents($payment, 'amount', 'PC1 sale ' . $number);
            if ($amount <= 0) {
                continue;
            }
            switch ($method) {
                case 'cash':
                    $cash = true;
                    break;
                case 'card':
                    $lines[] = PostedLines::entry($desk->ledger->roleAccount('card'), $amount, 0, null, null);
                    $nonCash += $amount;
                    break;
                case 'check':
                    $lines[] = PostedLines::entry($desk->ledger->roleAccount('checks'), $amount, 0, null, null);
                    $check = CutoverRow::optionalText($payment, 'reference') ?? 'PC1';
                    $nonCash += $amount;
                    break;
                case 'gift_certificate':
                    $certificate = $this->build->certificates[CutoverRow::text($payment, 'reference', 'PC1 sale ' . $number)] ?? throw new RuntimeException('PC1 sale ' . $number . ' takes a gift certificate PC2 does not hold');
                    $lines[] = PostedLines::entry($desk->ledger->roleAccount('gift_certificate'), $amount, 0, 'gift_certificate', $certificate);
                    $nonCash += $amount;
                    break;
                case 'consignor_balance':
                    $vendor = $this->build->vendorId(CutoverRow::text($payment, 'reference', 'PC1 sale ' . $number));
                    $desk->buyers->save($cart['ticket_id'], $vendor);
                    $lines[] = PostedLines::entry($desk->ledger->roleAccount('vendor_payable'), $amount, 0, 'vendor', $vendor);
                    $nonCash += $amount;
                    break;
                default:
                    throw new RuntimeException('PC1 sale ' . $number . ' was paid by ' . (is_string($method) ? $method : '?') . ', which PC2 does not take');
            }
        }
        $due = $cart['due'];
        if ($cash) {
            $left = $due - $nonCash;
            if ($left < 1) {
                throw new RuntimeException('PC1 sale ' . $number . ' took cash, but PC2 has nothing left for cash');
            }
            $lines[] = PostedLines::entry($desk->ledger->roleAccount('cash'), $left, 0, null, null);

            return ['lines' => $lines, 'sum' => $due, 'check' => $check, 'cash' => $left];
        }
        if ($lines === []) {
            throw new RuntimeException('PC1 sale ' . $number . ' has no tender');
        }
        if ($nonCash !== $due) {
            $lines[0]['debit'] += $due - $nonCash;
            if ($lines[0]['debit'] < 1) {
                throw new RuntimeException('PC1 sale ' . $number . ' is paid more than PC2 asks');
            }
            $this->report->note('Tenders', 'PC1 sale ' . $number . ': PC1 took ' . CutoverReport::money($nonCash) . ', PC2 asks ' . CutoverReport::money($due) . '; the first tender carries the difference.');
        }

        return ['lines' => $lines, 'sum' => $due, 'check' => $check, 'cash' => 0];
    }

    /**
     * PC1 "store absorbed": a piece that left without being rung up. PC2 posts
     * it as a missed sale (the vendor gets their share; owner only).
     *
     * @param array<string, mixed> $sale
     */
    private function missed(CutoverDesk $desk, array $sale, string $day): void
    {
        $number = CutoverRow::text($sale, 'sale_number', 'a PC1 sale');
        $lines = $this->lines[CutoverRow::text($sale, 'sale_id', 'PC1 sale ' . $number)] ?? [];
        foreach ($lines as $line) {
            $item = $this->build->items[CutoverRow::text($line, 'item_id', 'PC1 sale ' . $number)] ?? throw new RuntimeException('PC1 sale ' . $number . ' names an item not on hand');
            $code = $desk->statements->bound('SELECT code FROM items WHERE id = ?::uuid', [$item]);
            $missed = new \PerfectConsign\Feature\Book\MissedSale($desk->postings, $desk->statements, $desk->journalAudit, new \PerfectConsign\Bootstrap\Actor($desk->session));
            $missed->record(
                RowValue::string($code[0]['code'] ?? null),
                CutoverRow::cents($line, 'unit_price', 'PC1 sale ' . $number) * CutoverRow::integer($line, 'quantity', 'PC1 sale ' . $number) - CutoverRow::cents($line, 'discount_amount', 'PC1 sale ' . $number),
                $day,
                'PC1 sale ' . $number . ': missed at register',
                bin2hex(random_bytes(16)),
            );
        }
    }

    /**
     * @param array<string, mixed> $sale
     */
    private function void(CutoverDesk $desk, array $sale, string $day): void
    {
        $saleId = CutoverRow::text($sale, 'sale_id', 'a PC1 sale');
        $journal = $this->sales[$saleId] ?? throw new RuntimeException('PC1 voided a sale from before the cut');
        $session = $this->sessions[CutoverRow::text($sale, 'register_session_id', 'a PC1 sale')] ?? throw new RuntimeException('PC1 voided a sale on a drawer that is not open');
        $desk->poster->voidSale($session, $day, $journal);
    }

    /**
     * Rent taken at the desk. Each month the receipt covers is charged first
     * where it is not yet, then the cash, card or check part is paid. A part
     * PC1 took from the vendor's sales balance at the desk is taken by PC2's
     * payout instead (rent from prior sales), and the report says so.
     *
     * @param array<string, mixed> $receipt
     */
    private function rent(CutoverDesk $desk, array $receipt, string $day): void
    {
        $id = CutoverRow::text($receipt, 'booth_rent_receipt_id', 'a PC1 rent receipt');
        $quote = $receipt['quoted_json'] ?? null;
        if (!is_array($quote) || !is_array($quote['lines'] ?? null)) {
            throw new RuntimeException('PC1 rent receipt ' . $id . ' has no lines');
        }
        foreach ($quote['lines'] as $line) {
            if (!is_array($line)) {
                continue;
            }
            $stay = $this->build->stays[CutoverRow::text($line, 'assignment_id', 'PC1 rent receipt ' . $id)] ?? throw new RuntimeException('PC1 rent receipt ' . $id . ' pays a stay that was not brought over');
            $pc1Period = CutoverRow::date($line, 'period_start') ?? throw new RuntimeException('PC1 rent receipt ' . $id . ' has a line with no month');
            // PC1 starts a move-in month on the move-in day; PC2's month starts on the cycle day.
            $month = $desk->statements->bound("SELECT to_char(rent_period_start(?::date), 'YYYY-MM-DD') AS period_start", [$pc1Period]);
            $period = RowValue::string($month[0]['period_start'] ?? null);
            // A month before the cut is in the opening as rent owed on the stay.
            if ($period < $this->plan->throughDay && $period <= $this->plan->cutDay) {
                continue;
            }
            $charged = $desk->statements->bound(
                "SELECT 1 AS found FROM journals WHERE posting_key = ? AND NOT is_reversal AND NOT EXISTS (SELECT 1 FROM journals AS undone WHERE undone.reverses_journal_id = journals.id)",
                ['rent-charge:' . $stay . ':' . $period]
            );
            if ($charged === []) {
                $desk->rent->chargeStay($stay, $period);
            }
        }
        $cash = 0;
        $card = 0;
        $checks = 0;
        $number = null;
        foreach ($this->copy->rows('booth_rent_receipt_tenders') as $tender) {
            if (($tender['booth_rent_receipt_id'] ?? null) !== $id) {
                continue;
            }
            $amount = CutoverRow::integer($tender, 'amount_cents', 'PC1 rent receipt ' . $id);
            match ($tender['method'] ?? null) {
                'cash' => $cash += $amount,
                'card' => $card += $amount,
                'check' => $checks += $amount,
                default => throw new RuntimeException('PC1 rent receipt ' . $id . ' was paid in a way PC2 does not take'),
            };
            if (($tender['method'] ?? null) === 'check') {
                $number = CutoverRow::optionalText($tender, 'reference') ?? 'PC1';
            }
        }
        $offset = is_int($quote['commission_offset_cents'] ?? null) ? $quote['commission_offset_cents'] : 0;
        if ($offset > 0) {
            $this->report->note('Rent from sales', 'PC1 rent receipt ' . $id . ' took ' . CutoverReport::money($offset) . ' from the vendor\'s sales at the desk; PC2 takes it at the payout.');
        }
        $session = $this->sessions[CutoverRow::text($receipt, 'register_session_id', 'PC1 rent receipt ' . $id)] ?? throw new RuntimeException('PC1 rent receipt ' . $id . ' was taken on a drawer that is not open');
        $vendor = $this->build->vendorId(CutoverRow::text($receipt, 'consignor_id', 'PC1 rent receipt ' . $id));
        $journal = $desk->postings->post(
            'post_rent_payment(?::uuid, ?, ?, ?, ?::date, ?, ?::uuid, ?, ?)',
            [$vendor, $cash, $card, $checks, $day, null, $session, $number, $cash > 0 ? $cash : null],
        );
        $this->keys->add('booth_rent_receipts', $id, 'journals', $journal);
    }

    private function charge(CutoverDesk $desk, string $day): void
    {
        // A stay paid ahead is charged and its prepayment applied by PC2 itself.
        (new \PerfectConsign\Feature\Rent\RentPaidAhead($desk->statements, $desk->postings))->apply($day);
        $rows = $desk->statements->bound(
            "SELECT stay.id::text AS id, to_char(rent_period_start(?::date), 'YYYY-MM-DD') AS period
             FROM booth_assignments AS stay
             WHERE stay.cancelled_on IS NULL AND stay.starts_on <= ?::date AND (stay.ends_on IS NULL OR stay.ends_on >= ?::date)
               AND rent_quote(stay.id, rent_period_start(?::date)) > 0
               AND live_journal('rent-charge:' || stay.id::text || ':' || rent_charge_suffix(rent_period_start(?::date))) IS NULL
             ORDER BY stay.id",
            [$day, $day, $day, $day, $day]
        );
        foreach ($rows as $row) {
            $desk->rent->chargeStay(RowValue::string($row['id'] ?? null), RowValue::string($row['period'] ?? null));
        }
        $this->report->note('Rent', 'PC2 charged ' . count($rows) . ' stays their rent on ' . $day . '.');
    }

    private function late(CutoverDesk $desk, string $day): void
    {
        $posted = (new \PerfectConsign\Feature\Rent\LateFeeDue($desk->statements, $desk->postings, new \PerfectConsign\Feature\Rent\LateFee($desk->postings)))->apply($day);
        $this->report->note('Late fees', 'PC2 posted ' . $posted . ' late fee' . ($posted === 1 ? '' : 's') . ' on ' . $day . '.');
    }

    /**
     * A late fee the store waived in PC1: PC2's fee on the same stay (the
     * newest not already waived) is waived on that day with PC1's note, with
     * the rent waive sign-off, as the rent screen does it.
     *
     * @param array<string, mixed> $fee
     */
    private function waive(CutoverDesk $desk, array $fee, string $day): void
    {
        $feeId = CutoverRow::text($fee, 'booth_rent_late_fee_id', 'a PC1 late fee');
        $what = 'PC1 late fee ' . $feeId;
        foreach ($this->copy->rows('booth_rent_receipts') as $receipt) {
            $lines = is_array($receipt['quoted_json'] ?? null) && is_array($receipt['quoted_json']['late_fee_lines'] ?? null) ? $receipt['quoted_json']['late_fee_lines'] : [];
            foreach ($lines as $line) {
                if (($receipt['status'] ?? null) === 'completed' && is_array($line) && ($line['late_fee_id'] ?? null) === $feeId) {
                    // PC1 marked it waived but still took it in a rent payment;
                    // the store has the money, so PC2 keeps the fee paid.
                    $this->report->note('Late fees', $what . ' was waived in PC1 on ' . $day . ' but also paid in PC1 rent receipt ' . (is_int($receipt['receipt_number'] ?? null) ? (string) $receipt['receipt_number'] : '?') . '; PC2 keeps it paid, as the money was taken.');

                    return;
                }
            }
        }
        $stay = $this->build->stays[CutoverRow::text($fee, 'assignment_id', $what)] ?? null;
        if ($stay === null) {
            $this->report->note('Late fees', $what . ' was waived in PC1 on a stay PC2 does not have, so there is nothing to waive.');

            return;
        }
        $rows = $desk->statements->bound(
            "SELECT journal.id::text AS id
             FROM journals AS journal
             WHERE journal.source_type = 'late_fee' AND NOT journal.is_reversal
               AND EXISTS (SELECT 1 FROM journal_lines AS line
                           WHERE line.journal_id = journal.id AND line.subledger_type = 'assignment' AND line.subledger_ref = ?)
               AND NOT EXISTS (SELECT 1 FROM journals AS undone WHERE undone.reverses_journal_id = journal.id)
             ORDER BY journal.posting_date DESC, journal.id DESC
             LIMIT 1",
            [$stay]
        );
        $journal = RowValue::optionalString($rows[0]['id'] ?? null);
        if ($journal === null) {
            throw new RuntimeException($what . ' was waived in PC1, but PC2 has no late fee on that stay to waive');
        }
        $vendor = $this->build->vendorId(CutoverRow::text($fee, 'consignor_id', $what));
        $note = CutoverRow::optionalText($fee, 'waive_note') ?? '';
        $desk->ceiling->second('rent.waive', $vendor, '', '', static function () use ($desk, $journal, $day, $note): void {
            (new \PerfectConsign\Feature\Rent\LateFee($desk->postings))->waive($journal, $day, $note);
        });
        $this->report->count('Late fees waived', 'late fees the store waived in PC1 in November, waived in PC2 the same day');
    }

    /**
     * The store's monthly payout, on the day PC1 ran it, through PC2's own
     * payout: the window, the close (rent taken from sales) and the checks.
     */
    private function payout(CutoverDesk $desk, string $day): void
    {
        $window = (new \PerfectConsign\Feature\Payout\PayoutWindow($desk->statements))->window($day);
        $runId = $desk->runs->ensureDraft($window['from'], $window['to'], $window['rent'], $day);
        $desk->ceiling->second('payout.close', $runId, '', '');
        $desk->runs->review($runId);
        $desk->settler->close($runId, $day);
        $desk->disburser->pay($runId, $day);
        $this->report->note('Payouts', 'PC2 paid ' . $window['from'] . ' through ' . $window['to'] . ' on ' . $day . '.');
    }
}
