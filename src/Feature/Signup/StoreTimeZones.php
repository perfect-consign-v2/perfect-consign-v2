<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Signup;

use PDO;
use PerfectConsign\Shared\Scalar\RowValue;
use RuntimeException;

/**
 * The time zones a new store may choose, read from platform.store_time_zones,
 * which holds the rule. A store's dates run on its own clock, so every new
 * store names one; none is assumed.
 */
final class StoreTimeZones
{
    /**
     * @return list<array{zone: string, label: string}>
     */
    public static function listed(PDO $pdo): array
    {
        $query = $pdo->query('SELECT zone, label FROM platform.store_time_zones ORDER BY sort_order');
        if ($query === false) {
            throw new RuntimeException('the store time zones could not be read');
        }
        $zones = [];
        foreach ($query->fetchAll(PDO::FETCH_ASSOC) as $row) {
            if (!is_array($row)) {
                continue;
            }
            $zones[] = [
                'zone' => RowValue::string($row['zone'] ?? null),
                'label' => RowValue::string($row['label'] ?? null),
            ];
        }

        return $zones;
    }
}
