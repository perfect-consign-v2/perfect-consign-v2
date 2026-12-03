<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PDO;
use RuntimeException;

/**
 * The database owner's connection, from PC2_DB_*, for tests that only touch
 * platform tables and so can run against any database the suite points at.
 */
final class PlatformOwner
{
    public static function pdo(): PDO
    {
        $values = [];
        foreach (['PC2_DB_HOST', 'PC2_DB_PORT', 'PC2_DB_NAME', 'PC2_DB_USER', 'PC2_DB_PASSWORD'] as $name) {
            $value = getenv($name);
            if (!is_string($value) || $value === '') {
                throw new RuntimeException($name . ' is required');
            }
            $values[$name] = $value;
        }

        return new PDO(
            'pgsql:host=' . $values['PC2_DB_HOST'] . ';port=' . $values['PC2_DB_PORT'] . ';dbname=' . $values['PC2_DB_NAME'],
            $values['PC2_DB_USER'],
            $values['PC2_DB_PASSWORD'],
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
        );
    }
}
