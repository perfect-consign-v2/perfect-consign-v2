<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Rent;

use PerfectApp\Session\Session;
use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Bootstrap\SaleCeiling;
use PerfectConsign\Feature\Rent\RentReceipt;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Tests\Feature\Coverage\BagSession;
use PerfectConsign\Tests\Support\CeilingStatements;
use PerfectConsign\Tests\Support\QuietAudit;
use PDO;
use PHPUnit\Framework\TestCase;

final class RentSignOffTest extends TestCase
{
    private const VENDOR = '01900000-0000-7000-8000-0000000000b1';

    public function testAnOwnerWaiveIsRecordedAgainstTheVendor(): void
    {
        $statements = $this->recording();
        $receipt = $this->receipt($statements, new BagSession([
            'actor_role' => 'owner',
            'actor_username' => 'ada',
            'actor_account' => '01900000-0000-7000-8000-0000000000aa',
            'owner_name' => 'ada',
        ]));

        $receipt->signOff(self::VENDOR, '', '');

        self::assertSame([['rent.waive', 'journal', self::VENDOR, null]], $statements->audits);
    }

    public function testAWaiveWithoutASignedInAccountIsRefused(): void
    {
        $statements = $this->recording();
        $receipt = $this->receipt($statements, new BagSession());

        try {
            $receipt->signOff(self::VENDOR, 'bob', 'right-pass');
            self::fail('a waive was signed off without an account');
        } catch (DatabaseRefusal $error) {
            self::assertSame('the signed-in account is missing', $error->getMessage());
        }
        self::assertSame([], $statements->audits);
    }

    private function receipt(Statements $statements, Session $session): RentReceipt
    {
        $actor = new Actor($session);
        $ceiling = new SaleCeiling(
            $statements,
            $actor,
            QuietAudit::journal($statements, $actor, $session),
            new Request('POST', '/', [], [], '', '', '127.0.0.1'),
        );
        $receipt = (new \ReflectionClass(RentReceipt::class))->newInstanceWithoutConstructor();
        \Closure::bind(function (SaleCeiling $ceiling): void {
            $this->ceiling = $ceiling;
        }, $receipt, RentReceipt::class)($ceiling);

        return $receipt;
    }

    private function recording(): CeilingStatements
    {
        return new CeilingStatements($this->createStub(PDO::class), [], []);
    }
}
