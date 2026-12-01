<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PDO;
use RuntimeException;

/**
 * The database owner's connection, from STALL_DB_*, for tests that only touch
 * platform tables and so can run against any database the suite points at.
 */
final class PlatformOwner
{
    public static function pdo(): PDO
    {
        $values = [];
        foreach (['STALL_DB_HOST', 'STALL_DB_PORT', 'STALL_DB_NAME', 'STALL_DB_USER', 'STALL_DB_PASSWORD'] as $name) {
            $value = getenv($name);
            if (!is_string($value) || $value === '') {
                throw new RuntimeException($name . ' is required');
            }
            $values[$name] = $value;
        }

        return new PDO(
            'pgsql:host=' . $values['STALL_DB_HOST'] . ';port=' . $values['STALL_DB_PORT'] . ';dbname=' . $values['STALL_DB_NAME'],
            $values['STALL_DB_USER'],
            $values['STALL_DB_PASSWORD'],
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
        );
    }
}
