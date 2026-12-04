<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Rent;

use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\Money;

/**
 * Reads the Collect rent form into what the person did: the bills they handed
 * over, the card and check amounts keyed, and the check's number. It decides
 * no money. post_rent_payment takes from the bills only what is still owed
 * after the card and the check, refuses more than the open rent, and keeps
 * the bills given so the change shows.
 */
final class RentPayment
{
    /**
     * cash is the cash amount typed, or null when the database takes it from
     * the bills handed over. handed is the bills given, or null when no cash
     * was given.
     *
     * @param array{cash: string, card: string, checks: string, tendered: string, check: string, way?: string} $tender
     * @return array{cash: ?int, card: int, checks: int, handed: ?int, check: string}
     */
    public function apply(array $tender, string $amount): array
    {
        $way = trim($tender['way'] ?? '');
        if ($way === 'cash') {
            return $this->paid(null, 0, 0, $this->minor(trim($tender['tendered']) !== '' ? $tender['tendered'] : $tender['cash']), '');
        }
        if ($way === 'card') {
            return $this->paid(0, $this->minor($tender['card']), 0, null, '');
        }
        if ($way === 'check') {
            return $this->paid(0, 0, $this->minor($tender['checks']), null, $tender['check']);
        }
        if ($way === 'split') {
            return $this->split($tender);
        }

        return $this->typed($tender, $amount);
    }

    /**
     * Bills with no separate tendered amount are what they handed over. With
     * a tendered amount, the cash typed is what pays and the tendered is the
     * bills given.
     *
     * @param array{cash: string, card: string, checks: string, tendered: string, check: string, way?: string} $tender
     * @return array{cash: ?int, card: int, checks: int, handed: ?int, check: string}
     */
    private function split(array $tender): array
    {
        $bills = $this->minor($tender['cash']);
        $card = $this->minor($tender['card']);
        $checks = $this->minor($tender['checks']);
        if ($bills < 1) {
            return $this->paid(0, $card, $checks, null, $tender['check']);
        }
        if (trim($tender['tendered']) === '') {
            return $this->paid(null, $card, $checks, $bills, $tender['check']);
        }

        return $this->paid($bills, $card, $checks, $this->minor($tender['tendered']), $tender['check']);
    }

    /**
     * The older form with no way chosen: the amount field is the receipt, and
     * the tenders typed must add up to it.
     *
     * @param array{cash: string, card: string, checks: string, tendered: string, check: string, way?: string} $tender
     * @return array{cash: ?int, card: int, checks: int, handed: ?int, check: string}
     */
    private function typed(array $tender, string $amount): array
    {
        $cash = $this->minor($tender['cash']);
        $card = $this->minor($tender['card']);
        $checks = $this->minor($tender['checks']);
        if ($cash + $card + $checks !== $this->minor($amount)) {
            throw new DatabaseRefusal('a rent receipt needs a tender');
        }
        $handed = null;
        if ($cash > 0) {
            $handed = trim($tender['tendered']) === '' ? $cash : $this->minor($tender['tendered']);
        }

        return $this->paid($cash, $card, $checks, $handed, $tender['check']);
    }

    /**
     * @return array{cash: ?int, card: int, checks: int, handed: ?int, check: string}
     */
    private function paid(?int $cash, int $card, int $checks, ?int $handed, string $check): array
    {
        return ['cash' => $cash, 'card' => $card, 'checks' => $checks, 'handed' => $handed, 'check' => trim($check)];
    }

    private function minor(string $raw): int
    {
        $raw = trim($raw);
        if ($raw === '' || $raw === '0' || $raw === '0.0' || $raw === '0.00') {
            return 0;
        }

        return Money::parseMinor($raw);
    }
}
