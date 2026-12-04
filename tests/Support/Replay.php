<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PDO;

/**
 * A test that posts on fixed days opens a replay, as the cutover load does:
 * the schema owner writes the replay record inside the test's own
 * transaction, which rolls back. The web's poster role cannot do this.
 */
final class Replay
{
    public static function open(PDO $pdo): void
    {
        if (!$pdo->inTransaction()) {
            throw new \LogicException('a replay belongs to a transaction');
        }
        $pdo->query("SELECT open_replay('test on fixed days')");
    }
}
