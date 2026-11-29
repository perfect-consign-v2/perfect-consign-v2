<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Rent;

/**
 * Rent rows for one rent month. Rent belongs to a stay, so a booth shows one row
 * for each stay that covers the month or still owes rent, and a bare row when
 * nobody holds it. The holder (the latest stay in the month) keeps the booth row.
 */
final class RentLines
{
    /**
     * @param array{
     *   booths: list<array<string, mixed>>,
     *   assignments: list<array<string, mixed>>,
     *   rates: list<array<string, mixed>>,
     *   charges: list<array<string, mixed>>,
     *   open_rent: list<array<string, mixed>>
     * } $facts
     * @return list<array{
     *   id: string,
     *   stay_id: ?string,
     *   anchor: string,
     *   code: string,
     *   name: string,
     *   vendor_id: ?string,
     *   vendor_name: ?string,
     *   rate_minor: ?int,
     *   charged: bool,
     *   chargeable: bool,
     *   charge_minor: ?int,
     *   journal_id: ?string,
     *   open_minor: int,
     *   charge_date: string,
     *   collect_amount: string
     * }>
     */
    public function build(array $facts, string $month, string $today, int $cycleDay = 1, ?string $periodStart = null): array
    {
        $span = RentSpan::cover($month, $today, $cycleDay, $periodStart);
        $book = [
            'stays' => RentBookFacts::stays($facts['assignments']),
            'owing' => RentBookFacts::owing($facts['open_rent']),
            'rates' => RentBookFacts::rates($facts['rates']),
            'charges' => RentBookFacts::charges($facts['charges'], $span->suffixes),
        ];
        $rows = [];
        foreach ($facts['booths'] as $booth) {
            $held = $this->held($book, RentBookFacts::text($booth['id'] ?? null), $span);
            array_push($rows, ...$this->boothRows($booth, $held, $book, $span));
        }
        usort(
            $rows,
            static fn (array $left, array $right): int => strnatcasecmp($left['code'], $right['code'])
        );

        return $rows;
    }

    /**
     * @param array<string, mixed> $booth
     * @param list<array{stay: array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}, open: int}> $held
     * @param array{
     *   stays: list<array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}>,
     *   owing: list<array{stay: array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}, open: int}>,
     *   rates: array{stays: array<string, int>, booths: array<string, int>},
     *   charges: array<string, array{journalId: string, amount: int}>
     * } $book
     * @return list<array{
     *   id: string,
     *   stay_id: ?string,
     *   anchor: string,
     *   code: string,
     *   name: string,
     *   vendor_id: ?string,
     *   vendor_name: ?string,
     *   rate_minor: ?int,
     *   charged: bool,
     *   chargeable: bool,
     *   charge_minor: ?int,
     *   journal_id: ?string,
     *   open_minor: int,
     *   charge_date: string,
     *   collect_amount: string
     * }>
     */
    private function boothRows(array $booth, array $held, array $book, RentSpan $span): array
    {
        $id = RentBookFacts::text($booth['id'] ?? null);
        $label = ['id' => $id, 'code' => RentBookFacts::text($booth['code'] ?? null), 'name' => RentBookFacts::text($booth['name'] ?? null)];
        if ($held === []) {
            $rate = $book['rates']['booths'][$id] ?? null;

            return $rate === null ? [] : [$this->present($label, null, $rate, null, 0, $span)];
        }
        $rows = [];
        foreach ($held as $stay) {
            $rows[] = $this->present(
                $label,
                $stay['stay'],
                $book['rates']['stays'][$stay['stay']['id']] ?? null,
                $book['charges'][$stay['stay']['id']] ?? null,
                $stay['open'],
                $span,
            );
        }
        $rows[0]['anchor'] = 'booth-' . $id;

        return $rows;
    }

    /**
     * Stays on this booth that cover the span, latest first, then stays that left before it but still owe rent.
     *
     * @param array{
     *   stays: list<array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}>,
     *   owing: list<array{stay: array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}, open: int}>,
     *   rates: array{stays: array<string, int>, booths: array<string, int>},
     *   charges: array<string, array{journalId: string, amount: int}>
     * } $book
     * @return list<array{stay: array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}, open: int}>
     */
    private function held(array $book, string $boothId, RentSpan $span): array
    {
        $open = [];
        foreach ($book['owing'] as $owed) {
            $open[$owed['stay']['id']] = $owed;
        }
        $held = [];
        foreach ($book['stays'] as $stay) {
            if ($this->covers($stay, $boothId, $span->start, $span->end)) {
                $held[] = ['stay' => $stay, 'open' => $open[$stay['id']]['open'] ?? 0];
                unset($open[$stay['id']]);
            }
        }
        usort(
            $held,
            static fn (array $left, array $right): int => strcmp($right['stay']['startsOn'], $left['stay']['startsOn'])
        );
        foreach ($open as $owed) {
            if ($owed['stay']['boothId'] === $boothId) {
                $held[] = $owed;
            }
        }

        return $held;
    }

    /**
     * @param array{id: string, code: string, name: string} $booth
     * @param array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}|null $stay
     * @param array{journalId: string, amount: int}|null $charge
     * @return array{
     *   id: string,
     *   stay_id: ?string,
     *   anchor: string,
     *   code: string,
     *   name: string,
     *   vendor_id: ?string,
     *   vendor_name: ?string,
     *   rate_minor: ?int,
     *   charged: bool,
     *   chargeable: bool,
     *   charge_minor: ?int,
     *   journal_id: ?string,
     *   open_minor: int,
     *   charge_date: string,
     *   collect_amount: string
     * }
     */
    private function present(array $booth, ?array $stay, ?int $rate, ?array $charge, int $balance, RentSpan $span): array
    {
        $figure = $this->figure($stay, $rate, $span);
        $holder = $this->holder($booth['id'], $stay);

        return [
            'id' => $booth['id'],
            'stay_id' => $holder['stay_id'],
            'anchor' => $holder['anchor'],
            'code' => $booth['code'],
            'name' => $booth['name'],
            'vendor_id' => $holder['vendor_id'],
            'vendor_name' => $holder['vendor_name'],
            'rate_minor' => $figure['amount'],
            'charged' => $charge !== null,
            'chargeable' => $figure['chargeable'],
            'charge_minor' => $charge['amount'] ?? null,
            'journal_id' => $charge['journalId'] ?? null,
            'open_minor' => $balance,
            'charge_date' => $figure['date'],
            'collect_amount' => $this->collect($balance),
        ];
    }

    /**
     * @param array{startsOn: string, endsOn: ?string}|null $stay
     * @return array{amount: ?int, chargeable: bool, date: string}
     */
    private function figure(?array $stay, ?int $rate, RentSpan $span): array
    {
        return RentFigure::posted(
            $rate,
            $stay['startsOn'] ?? null,
            $stay['endsOn'] ?? null,
            $span->month,
            $span->today,
            $span->day,
            $span->period,
        );
    }

    private function collect(int $balance): string
    {
        if ($balance <= 0) {
            return '';
        }

        return intdiv($balance, 100) . '.' . str_pad((string) ($balance % 100), 2, '0', STR_PAD_LEFT);
    }

    /**
     * @param array{boothId: string, startsOn: string, endsOn: ?string} $stay
     */
    private function covers(array $stay, string $boothId, string $start, string $end): bool
    {
        if ($stay['boothId'] !== $boothId || $stay['startsOn'] > $end) {
            return false;
        }

        return $stay['endsOn'] === null || $stay['endsOn'] >= $start;
    }

    /**
     * @param array{id: string, vendorId: string, vendorName: string}|null $stay
     * @return array{stay_id: ?string, anchor: string, vendor_id: ?string, vendor_name: ?string}
     */
    private function holder(string $boothId, ?array $stay): array
    {
        if ($stay === null) {
            return ['stay_id' => null, 'anchor' => 'booth-' . $boothId, 'vendor_id' => null, 'vendor_name' => null];
        }

        return ['stay_id' => $stay['id'], 'anchor' => 'stay-' . $stay['id'], 'vendor_id' => $stay['vendorId'], 'vendor_name' => $stay['vendorName']];
    }
}
