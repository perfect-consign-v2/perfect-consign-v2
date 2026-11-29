<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Rent;

use PerfectApp\Session\Session;
use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Bootstrap\AuditAuthority;
use PerfectConsign\Bootstrap\SaleCeiling;
use PerfectConsign\Feature\Rent\RentReceipt;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Tests\Feature\Coverage\BagSession;
use PerfectConsign\Tests\Support\QuietAudit;
use PerfectConsign\Tests\Support\SignOffStatements;
use PDO;
use PHPUnit\Framework\TestCase;

/**
 * A rent waive is signed off through the database's second-signature rule.
 */
final class RentSignOffTest extends TestCase
{
    private const VENDOR = '01900000-0000-7000-8000-0000000000b1';

    private const CASHIER = '01900000-0000-7000-8000-0000000000c1';

    private const MANAGER = '01900000-0000-7000-8000-0000000000d1';

    public function testAWaiveNoOneElseMustSignIsRecordedAgainstTheVendor(): void
    {
        $statements = new SignOffStatements($this->createStub(PDO::class), false);
        $receipt = $this->receipt($this->ceiling($statements, $this->owner()));

        $receipt->signOff(self::VENDOR, '', '');

        self::assertSame([['rent.waive', 'journal', self::VENDOR, null]], $statements->audits);
        self::assertSame(['stall_sign_off'], $statements->calls);
    }

    public function testAWaiveWithoutASignedInAccountIsRefused(): void
    {
        $statements = new SignOffStatements($this->createStub(PDO::class), false);
        $receipt = $this->receipt($this->ceiling($statements, new BagSession()));

        try {
            $receipt->signOff(self::VENDOR, 'bea', 'right-pass');
            self::fail('a waive was signed off without an account');
        } catch (DatabaseRefusal $error) {
            self::assertSame('the signed-in account is missing', $error->getMessage());
        }
        self::assertSame([], $statements->audits);
    }

    public function testACashierWaiveNamesTheManagerWhoSigned(): void
    {
        $statements = new SignOffStatements($this->createStub(PDO::class), true, $this->manager());
        $receipt = $this->receipt($this->ceiling($statements, $this->cashier()));

        $receipt->signOff(self::VENDOR, ' Bea ', 'right-pass');

        self::assertSame([['rent.waive', 'journal', self::VENDOR, 'bea']], $statements->audits);
        self::assertSame(['stall_override_attempts', 'stall_override_clear', 'stall_sign_off'], $statements->calls);
    }

    public function testAWrongSecondPasswordIsCountedAndNothingIsRecorded(): void
    {
        $statements = new SignOffStatements($this->createStub(PDO::class), true, $this->manager());
        $receipt = $this->receipt($this->ceiling($statements, $this->cashier()));

        try {
            $receipt->signOff(self::VENDOR, 'bea', 'wrong-pass');
            self::fail('a wrong second password signed off a waive');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a second person has to sign this', $error->getMessage());
        }
        self::assertSame([], $statements->audits);
        self::assertSame(['stall_override_attempts', 'stall_override_record'], $statements->calls);
    }

    public function testNoOneCanBeTheirOwnSecondSignature(): void
    {
        $statements = new SignOffStatements($this->createStub(PDO::class), true, $this->manager());
        $ceiling = $this->ceiling($statements, $this->cashier());

        $signed = \Closure::bind(
            fn (string $user, string $password, string $account): AuditAuthority => $this->authority($user, $password, $account),
            $ceiling,
            SaleCeiling::class
        );
        self::assertSame('bea', $signed('bea', 'right-pass', self::CASHIER)->username);
        try {
            $signed('bea', 'right-pass', self::MANAGER);
            self::fail('a manager signed for their own account');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a second person has to sign this', $error->getMessage());
        }
    }

    private function ceiling(SignOffStatements $statements, Session $session): SaleCeiling
    {
        $actor = new Actor($session);

        return new SaleCeiling(
            $statements,
            $actor,
            QuietAudit::journal($statements, $actor, $session),
            new Request('POST', '/', [], [], '', '', '127.0.0.1'),
        );
    }

    private function receipt(SaleCeiling $ceiling): RentReceipt
    {
        $receipt = (new \ReflectionClass(RentReceipt::class))->newInstanceWithoutConstructor();
        \Closure::bind(function (SaleCeiling $ceiling): void {
            $this->ceiling = $ceiling;
        }, $receipt, RentReceipt::class)($ceiling);

        return $receipt;
    }

    private function owner(): BagSession
    {
        return new BagSession([
            'owner_slug' => 'mall',
            'signed_in_at' => (string) time(),
            'last_seen_at' => (string) time(),
            'actor_role' => 'owner',
            'actor_username' => 'ada',
            'actor_account' => '01900000-0000-7000-8000-0000000000aa',
            'owner_name' => 'ada',
        ]);
    }

    private function cashier(): BagSession
    {
        return new BagSession([
            'owner_slug' => 'mall',
            'signed_in_at' => (string) time(),
            'last_seen_at' => (string) time(),
            'actor_role' => 'cashier',
            'actor_username' => 'cal',
            'actor_account' => self::CASHIER,
            'owner_name' => 'Cal',
        ]);
    }

    /**
     * @return array<string, string>
     */
    private function manager(): array
    {
        return [
            'id' => self::MANAGER,
            'username' => 'bea',
            'password_hash' => password_hash('right-pass', PASSWORD_DEFAULT),
        ];
    }
}
