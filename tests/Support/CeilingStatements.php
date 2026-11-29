<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PerfectConsign\Shared\Database\Statements;
use PDO;

/**
 * Statements for a mall that needs a second signature: each staff account's discount and tax-free
 * ceilings come from $ceilings, the override lookup finds $manager, and every audit row and
 * override-attempt call is kept for the test to read.
 */
final class CeilingStatements extends Statements
{
    /** @var list<array{0: mixed, 1: mixed, 2: mixed, 3: mixed}> */
    public array $audits = [];

    /** @var list<string> */
    public array $calls = [];

    /**
     * @param array<string, array<string, int>> $ceilings
     * @param array<string, string> $manager
     */
    public function __construct(PDO $pdo, private readonly array $ceilings, private readonly array $manager)
    {
        parent::__construct($pdo);
    }

    public function affected(string $sql, array $params): int
    {
        if (str_contains($sql, 'INSERT INTO audit_events')) {
            $this->audits[] = [$params[2] ?? null, $params[3] ?? null, $params[4] ?? null, $params[11] ?? null];
        }

        return 1;
    }

    public function rows(string $sql): array
    {
        return [['require_second_signature' => true]];
    }

    public function bound(string $sql, array $params): array
    {
        foreach (['stall_override_attempts', 'stall_override_record', 'stall_override_clear'] as $call) {
            if (str_contains($sql, $call)) {
                $this->calls[] = $call;

                return $call === 'stall_override_attempts' ? [['attempts' => 0]] : [];
            }
        }
        if (str_contains($sql, 'AS ceiling')) {
            $column = str_contains($sql, 'discount_ceiling_bps') ? 'discount_ceiling_bps' : 'tax_free_ceiling_minor';
            $account = $params[0] ?? null;
            $row = is_string($account) ? ($this->ceilings[$account] ?? null) : null;

            return $row === null ? [] : [['ceiling' => $row[$column]]];
        }
        if (str_contains($sql, 'password_hash')) {
            return [$this->manager];
        }

        return [];
    }
}
