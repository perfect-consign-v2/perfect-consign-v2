<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Feature\Mall\MallSettings;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\Money;
use PerfectConsign\Shared\Http\Request;

final class SaleCheckout
{
    public function __construct(
        private readonly CheckoutBasket $basket,
        private readonly TenderSplit $tenders,
        private readonly SalePoster $poster,
        private readonly MallSettings $mall,
        private readonly SaleHold $sales,
        private readonly TicketCustomer $customers,
    ) {
    }

    /**
     * @return array{path: string, notice: string, journal_id: string, journal_no: int}
     */
    private function collect(string $slug, string $session, Request $request): array
    {
        $cart = $this->basket->cart($session);
        $replayed = $this->replayed($slug, $cart, $request);
        if ($replayed !== null) {
            return $replayed;
        }

        return $this->take($slug, $session, $request, $cart);
    }

    /**
     * @param array{
     *     ticket_id: string,
     *     posting_key: string,
     *     lines: list<array{line_no: int, item_id: string, code: string, description: string, vendor: string, vendor_id: string, price: int, quantity: int, commission: int, tax: int, discount: int, store_discount: int}>,
     *     due: int,
     *     buyer_id: string,
     *     buyer_name: string
     * } $cart
     * @return array{path: string, notice: string, journal_id: string, journal_no: int}
     */
    private function take(string $slug, string $session, Request $request, array $cart): array
    {
        $this->sales->refuse($slug);
        $deposits = $this->basket->deposits($cart['ticket_id']);
        $holding = $request->field('hold') === '1';
        $entered = $this->entered($request, $holding, $cart, $deposits);
        if ($holding && $entered['sum'] < $cart['due'] - $deposits) {
            return $this->hold($slug, $session, $cart, $entered);
        }

        return $this->settle($slug, $session, $request, $cart, $entered);
    }

    /**
     * @param array{ticket_id: string, posting_key: string, due: int} $cart
     * @return array{path: string, notice: string, journal_id: string, journal_no: int}|null
     */
    private function replayed(string $slug, array $cart, Request $request): ?array
    {
        $ticketKey = is_string($cart['posting_key'] ?? null) ? $cart['posting_key'] : '';
        $offered = $request->field('posting_key');
        if ($offered !== '' && $ticketKey !== '' && $offered !== $ticketKey) {
            throw new DatabaseRefusal('the ticket key does not match');
        }
        $replayKey = $ticketKey !== '' ? $ticketKey : $offered;
        if ($replayKey === '') {
            return null;
        }
        $replay = $this->poster->replay($replayKey);
        if ($replay === null) {
            return null;
        }

        return [
            'path' => '/' . $slug . '/pos',
            'notice' => 'Sale posted.',
            'journal_id' => $replay,
            'journal_no' => $this->poster->number($replay),
        ];
    }

    /**
     * @param array{ticket_id: string, due: int, buyer_id: string} $cart
     * @return array{
     *     lines: list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>,
     *     sum: int,
     *     check: ?string,
     *     cash: int
     * }
     */
    private function entered(Request $request, bool $holding, array $cart, int $deposits): array
    {
        if ($holding) {
            return $this->tenders->read($request, $cart['buyer_id']);
        }
        $held = $this->basket->heldSplit($cart['ticket_id'], $cart['due'], $deposits);
        if ($held !== null) {
            return $held;
        }

        return $this->tenders->read($request, $cart['buyer_id']);
    }

    /**
     * @param array{ticket_id: string, due: int, buyer_id: string, buyer_name: string} $cart
     * @param array{
     *     lines: list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>,
     *     sum: int,
     *     check: ?string,
     *     cash: int
     * } $entered
     * @return array{path: string, notice: string, journal_id: string, journal_no: int}
     */
    private function hold(string $slug, string $session, array $cart, array $entered): array
    {
        $customer = $this->customers->current($cart['ticket_id']);
        if ($customer['id'] === '') {
            throw new DatabaseRefusal('Choose a customer to hold a layaway.');
        }
        $this->basket->holdLayaway($session, $this->mall->today(), $cart['ticket_id'], $entered);
        $name = $customer['name'] !== '' ? $customer['name'] : 'the customer';

        return [
            'path' => '/' . $slug . '/pos/layaway/' . $cart['ticket_id'],
            'notice' => 'Layaway held for ' . $name . '.',
            'journal_id' => '',
            'journal_no' => 0,
        ];
    }

    /**
     * @param array{
     *     ticket_id: string,
     *     posting_key: string,
     *     lines: list<array{line_no: int, item_id: string, code: string, description: string, vendor: string, vendor_id: string, price: int, quantity: int, commission: int, tax: int, discount: int, store_discount: int}>,
     *     due: int
     * } $cart
     * @param array{
     *     lines: list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>,
     *     sum: int,
     *     check: ?string,
     *     cash: int
     * } $entered
     * @return array{path: string, notice: string, journal_id: string, journal_no: int}
     */
    private function settle(string $slug, string $session, Request $request, array $cart, array $entered): array
    {
        $received = $request->field('cash_received');
        $journalId = $this->poster->pay(
            $session,
            $this->mall->today(),
            $cart,
            $entered,
            $received === '' ? null : Money::parseMinor($received),
        );
        $this->sales->keep($slug, $journalId, $this->poster->tendered($journalId));

        return [
            'path' => '/' . $slug . '/pos',
            'notice' => 'Sale posted.',
            'journal_id' => $journalId,
            'journal_no' => $this->poster->number($journalId),
        ];
    }

    /**
     * @return array{path: string, notice: string, journal_id: string, journal_no: int}
     */
    public function pay(string $slug, string $session, Request $request): array
    {
        return $this->collect($slug, $session, $request);
    }
}
