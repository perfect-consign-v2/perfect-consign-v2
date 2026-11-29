<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Rent;

use InvalidArgumentException;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * Reads the rent book's database rows into stays, stay rates, live charges by stay, and stays that still owe.
 */
final class RentBookFacts
{
    /**
     * @param list<array<string, mixed>> $rows
     * @return list<array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}>
     */
    public static function stays(array $rows): array
    {
        $stays = [];
        foreach ($rows as $row) {
            $stays[] = self::stay($row);
        }

        return $stays;
    }

    /**
     * @param array<string, mixed> $row
     * @return array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}
     */
    private static function stay(array $row): array
    {
        return [
            'id' => self::text($row['stay_id'] ?? null),
            'boothId' => self::text($row['booth_id'] ?? null),
            'vendorId' => self::text($row['vendor_id'] ?? null),
            'vendorName' => self::text($row['vendor_name'] ?? null),
            'startsOn' => self::day($row['starts_on'] ?? null),
            'endsOn' => self::endDate($row['ends_on'] ?? null),
        ];
    }

    private static function endDate(mixed $ends): ?string
    {
        if ($ends === null || $ends === '') {
            return null;
        }

        return self::day($ends);
    }

    /**
     * A rate row names its stay, or only its booth when nobody holds the booth.
     *
     * @param list<array<string, mixed>> $rows
     * @return array{stays: array<string, int>, booths: array<string, int>}
     */
    public static function rates(array $rows): array
    {
        $amounts = ['stays' => [], 'booths' => []];
        foreach ($rows as $row) {
            $amount = RowValue::integer($row['amount_minor'] ?? null);
            $stay = RowValue::optionalString($row['stay_id'] ?? null);
            if ($stay === null || $stay === '') {
                $amounts['booths'][self::text($row['booth_id'] ?? null)] = $amount;
                continue;
            }
            $amounts['stays'][$stay] = $amount;
        }

        return $amounts;
    }

    /**
     * Live charges by stay. The posting key is rent-charge:<stay>:<period>.
     *
     * @param list<array<string, mixed>> $rows
     * @param list<string> $suffixes
     * @return array<string, array{journalId: string, amount: int}>
     */
    public static function charges(array $rows, array $suffixes): array
    {
        $live = [];
        foreach ($rows as $row) {
            $stayId = self::chargeStay($row, $suffixes);
            if ($stayId === null) {
                continue;
            }
            $live[$stayId] = [
                'journalId' => self::text($row['journal_id'] ?? null),
                'amount' => RowValue::integer($row['debit_total_minor'] ?? null),
            ];
        }

        return $live;
    }

    /**
     * @param array<string, mixed> $row
     * @param list<string> $suffixes
     */
    private static function chargeStay(array $row, array $suffixes): ?string
    {
        if (in_array($row['reversed'] ?? false, [true, 1, '1', 't', 'true'], true)) {
            return null;
        }
        $key = self::text($row['posting_key'] ?? null);
        $prefix = 'rent-charge:';
        if (!str_starts_with($key, $prefix)) {
            return null;
        }
        foreach ($suffixes as $suffix) {
            $tail = ':' . $suffix;
            if (str_ends_with($key, $tail)) {
                return substr($key, strlen($prefix), -strlen($tail));
            }
        }

        return null;
    }

    /**
     * Stays that still owe rent, with the stay itself so a stay that left before the month still shows.
     *
     * @param list<array<string, mixed>> $rows
     * @return list<array{stay: array{id: string, boothId: string, vendorId: string, vendorName: string, startsOn: string, endsOn: ?string}, open: int}>
     */
    public static function owing(array $rows): array
    {
        $owing = [];
        foreach ($rows as $row) {
            $amount = RowValue::integer($row['open_minor'] ?? null);
            if ($amount <= 0) {
                continue;
            }
            $owing[] = ['stay' => self::stay($row), 'open' => $amount];
        }

        return $owing;
    }

    private static function day(mixed $value): string
    {
        if (!is_string($value) || preg_match('/^\d{4}-\d{2}-\d{2}/', $value) !== 1) {
            throw new InvalidArgumentException('a rent date is YYYY-MM-DD');
        }

        return substr($value, 0, 10);
    }

    public static function text(mixed $value): string
    {
        $text = RowValue::string($value);
        if ($text === '') {
            throw new InvalidArgumentException('a rent field is missing');
        }

        return $text;
    }
}
