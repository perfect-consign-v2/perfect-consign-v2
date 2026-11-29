<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Admin;

use PerfectConsign\Bootstrap\SignInFailureRetention;
use PerfectConsign\Bootstrap\SignInLocked;
use PerfectConsign\Feature\Admin\Mfa\AdminMfaFailures;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Tests\Support\QuietAudit;
use PerfectConsign\Tests\Support\ScriptPdo;
use PHPUnit\Framework\TestCase;
use Psr\Log\NullLogger;

final class AdminMfaGuardTest extends TestCase
{
    private const EMAIL = 'admin@example.test';

    public function testAnOpenAttemptRunsTheWorkInsideItsOwnTransaction(): void
    {
        $pdo = $this->counted(4, 39, 19);
        $inside = null;

        $result = $this->failures($pdo)->guard(self::EMAIL, static function () use ($pdo, &$inside): string {
            $inside = $pdo->inTransaction();

            return 'checked';
        });

        self::assertSame('checked', $result);
        self::assertTrue($inside);
        self::assertFalse($pdo->inTransaction());
    }

    public function testEachLimitLocksTheAttemptBeforeTheWorkRuns(): void
    {
        foreach ([[5, 0, 0], [0, 40, 0], [0, 0, 20]] as [$pair, $client, $email]) {
            $pdo = $this->counted($pair, $client, $email);
            $ran = false;
            try {
                $this->failures($pdo)->guard(self::EMAIL, static function () use (&$ran): bool {
                    $ran = true;

                    return true;
                });
                self::fail('a locked admin got a code check');
            } catch (SignInLocked $error) {
                self::assertSame('Too many sign-in attempts. Try again in a few minutes.', $error->getMessage());
            }
            self::assertFalse($ran);
            self::assertFalse($pdo->inTransaction());
        }
    }

    public function testAThrowingCheckRollsTheAttemptBack(): void
    {
        $pdo = $this->counted(0, 0, 0);
        try {
            $this->failures($pdo)->guard(self::EMAIL, static function (): never {
                throw new \RuntimeException('the code check broke');
            });
            self::fail('a broken code check passed');
        } catch (\RuntimeException $error) {
            self::assertSame('the code check broke', $error->getMessage());
        }
        self::assertFalse($pdo->inTransaction());
    }

    public function testAnOuterTransactionIsLeftToItsOwner(): void
    {
        $pdo = $this->counted(0, 0, 0);
        $pdo->beginTransaction();

        self::assertSame(7, $this->failures($pdo)->guard(self::EMAIL, static fn (): int => 7));
        self::assertTrue($pdo->inTransaction());

        try {
            $this->failures($pdo)->guard(self::EMAIL, static function (): never {
                throw new \RuntimeException('inner refusal');
            });
            self::fail('the inner refusal was swallowed');
        } catch (\RuntimeException $error) {
            self::assertSame('inner refusal', $error->getMessage());
        }
        self::assertTrue($pdo->inTransaction());
        $pdo->rollBack();
    }

    private function counted(int $pair, int $client, int $email): ScriptPdo
    {
        $pdo = new ScriptPdo();
        $pdo->onPrepare('AND client_address = ?', [['count' => $pair]]);
        $pdo->onPrepare('WHERE client_address = ?', [['count' => $client]]);
        $pdo->onPrepare('WHERE email = ?', [['count' => $email]]);

        return $pdo;
    }

    private function failures(ScriptPdo $pdo): AdminMfaFailures
    {
        $request = new Request('POST', '/admin/mfa', [], [], '', '', '127.0.0.1');

        return new AdminMfaFailures(
            $pdo,
            $request,
            new NullLogger(),
            QuietAudit::admin($pdo, $request),
            new SignInFailureRetention($pdo),
        );
    }
}
