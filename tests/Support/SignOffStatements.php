<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PDO;
use PerfectConsign\Shared\Database\Statements;

/**
 * Statements for a second signature: stall_sign_off_needed answers $needed, the override lookup
 * finds $manager (or no one), and every audit row and override-attempt call is kept for the test.
 */
final class SignOffStatements extends Statements
{
    /** @var list<array{0: mixed, 1: mixed, 2: mixed, 3: mixed}> */
    public array $audits = [];

    /** @var list<string> */
    public array $calls = [];

    /**
     * @param array<string, string> $manager
     */
    public function __construct(PDO $pdo, private readonly bool $needed, private readonly array $manager = [])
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

    public function bound(string $sql, array $params): array
    {
        foreach (['stall_override_attempts', 'stall_override_record', 'stall_override_clear'] as $call) {
            if (str_contains($sql, $call)) {
                $this->calls[] = $call;

                return $call === 'stall_override_attempts' ? [['attempts' => 0]] : [];
            }
        }
        if (str_contains($sql, 'stall_sign_off_needed')) {
            return [['needed' => $this->needed ? 'true' : 'false']];
        }
        if (str_contains($sql, 'stall_sign_off(')) {
            $this->calls[] = 'stall_sign_off';

            return [['kept' => 'true']];
        }
        if (str_contains($sql, 'password_hash')) {
            return $this->manager === [] ? [] : [$this->manager];
        }

        return [];
    }
}
