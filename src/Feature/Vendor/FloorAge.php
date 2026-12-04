<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Vendor;

use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * Days on the floor and the colour band on a vendor's items page, read from
 * the database (item_floor_ages, item_age_bands). The day count starts at
 * business_date(), and the bands and the legend come from the same rows.
 */
final class FloorAge
{
    public function __construct(private readonly Statements $statements)
    {
    }

    /**
     * @param list<string> $ids
     * @return array<string, array{days: ?int, band: ?int}>
     */
    public function of(array $ids): array
    {
        $ids = array_values(array_filter(
            $ids,
            static fn (string $id): bool => preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i', $id) === 1,
        ));
        if ($ids === []) {
            return [];
        }
        $aged = [];
        $rows = $this->statements->bound(
            'SELECT item_id::text AS item_id, days_on_floor, age_band FROM item_floor_ages(?::uuid[])',
            ['{' . implode(',', $ids) . '}']
        );
        foreach ($rows as $row) {
            $aged[RowValue::string($row['item_id'] ?? null)] = [
                'days' => self::whole($row['days_on_floor'] ?? null),
                'band' => self::whole($row['age_band'] ?? null),
            ];
        }

        return $aged;
    }

    /**
     * The legend lines, one per band: "0–30 days", "31–60 days", "91 or more days".
     *
     * @return list<array{band: int, words: string}>
     */
    public function legend(): array
    {
        $lines = [];
        $from = 0;
        foreach ($this->statements->bound('SELECT band, up_to_days FROM item_age_bands ORDER BY band', []) as $row) {
            $upTo = self::whole($row['up_to_days'] ?? null);
            $lines[] = [
                'band' => RowValue::integer($row['band'] ?? null),
                'words' => $upTo === null ? $from . ' or more days' : $from . '–' . $upTo . ' days',
            ];
            $from = $upTo === null ? $from : $upTo + 1;
        }

        return $lines;
    }

    private static function whole(mixed $value): ?int
    {
        return $value === null ? null : RowValue::integer($value);
    }
}
