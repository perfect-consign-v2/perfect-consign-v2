<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Admin;

use PerfectConsign\Feature\Admin\Mfa\AdminMfaSeal;
use PerfectConsign\Feature\Admin\Mfa\AdminMfaStore;
use PerfectConsign\Feature\Admin\Mfa\Totp;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Tests\Support\QuietAudit;
use PerfectConsign\Tests\Support\ScriptPdo;
use PHPUnit\Framework\TestCase;

final class AdminMfaAcceptedStepTest extends TestCase
{
    private const ADMIN = '01900000-0000-7000-8000-0000000000aa';

    private const NOW = 1_790_000_000;

    public function testTheCurrentCodeIsAcceptedAtItsStep(): void
    {
        $raw = Totp::generateSecret();
        $step = Totp::stepForTime(self::NOW);
        $store = $this->store($raw, $step - 5);

        self::assertSame($step, $store->acceptedStep(self::ADMIN, Totp::codeForStep($raw, $step), self::NOW));
        self::assertSame($step + 1, $store->acceptedStep(self::ADMIN, Totp::codeForStep($raw, $step + 1), self::NOW));
    }

    public function testAReplayedWrongOrFarCodeIsRefused(): void
    {
        $raw = Totp::generateSecret();
        $step = Totp::stepForTime(self::NOW);

        self::assertNull($this->store($raw, $step)->acceptedStep(self::ADMIN, Totp::codeForStep($raw, $step), self::NOW));
        $store = $this->store($raw, 0);
        self::assertNull($store->acceptedStep(self::ADMIN, Totp::codeForStep($raw, $step + 3), self::NOW));
        self::assertNull($store->acceptedStep(self::ADMIN, 'abcdef', self::NOW));
    }

    public function testAnAdminWithoutAConfirmedSecretHasNoStep(): void
    {
        $pdo = new ScriptPdo();
        $pdo->onPrepare('mfa_last_used_step', []);
        $store = new AdminMfaStore($pdo, QuietAudit::admin($pdo, new Request('POST', '/', [], [], '', '', '127.0.0.1')));

        self::assertNull($store->acceptedStep(self::ADMIN, '123456', self::NOW));
    }

    private function store(string $raw, int $lastStep): AdminMfaStore
    {
        $pdo = new ScriptPdo();
        $pdo->onPrepare('mfa_last_used_step', [[
            'mfa_secret' => AdminMfaSeal::seal($raw),
            'mfa_last_used_step' => (string) $lastStep,
        ]]);

        return new AdminMfaStore($pdo, QuietAudit::admin($pdo, new Request('POST', '/', [], [], '', '', '127.0.0.1')));
    }
}
