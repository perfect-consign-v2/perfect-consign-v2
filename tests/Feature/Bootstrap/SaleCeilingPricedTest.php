<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Bootstrap;

use PerfectApp\Session\Session;
use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Bootstrap\SaleCeiling;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Tests\Feature\Coverage\BagSession;
use PerfectConsign\Tests\Support\CeilingStatements;
use PerfectConsign\Tests\Support\QuietAudit;
use PDO;
use PHPUnit\Framework\TestCase;

final class SaleCeilingPricedTest extends TestCase
{
    private const CASHIER = '01900000-0000-7000-8000-0000000000c1';

    private const MANAGER = '01900000-0000-7000-8000-0000000000c2';

    private const OWNER = '01900000-0000-7000-8000-0000000000aa';

    public function testNoSignedInRoleRecordsNothing(): void
    {
        $statements = $this->statements();
        $ceiling = $this->ceiling($statements, new BagSession());

        $ceiling->priced('percent', 2500, '', '', 'ticket-1');
        $ceiling->priced('amount', 500, '', '', 'ticket-1');
        $ceiling->waived('resale', '', '', 'ticket-1');

        self::assertSame([], $statements->audits);
    }

    public function testAnOwnerDiscountIsRecordedWithoutASecondSignature(): void
    {
        $statements = $this->statements();
        $ceiling = $this->ceiling($statements, $this->owner());

        $ceiling->priced('percent', 2500, '', '', 'ticket-1');
        $ceiling->priced('amount', 700, '', '', 'ticket-2');
        $ceiling->priced('percent', null, '', '', 'ticket-3');
        $ceiling->priced(null, 2500, '', '', 'ticket-4');
        $ceiling->priced('fixed', 2500, '', '', 'ticket-5');

        self::assertSame([
            ['sale.discount', 'ticket', 'ticket-1', null],
            ['sale.discount', 'ticket', 'ticket-2', null],
        ], $statements->audits);
    }

    public function testAWaiveWithAReasonIsATaxFreeSale(): void
    {
        $statements = $this->statements();
        $ceiling = $this->ceiling($statements, $this->owner());

        $ceiling->waived(null, '', '', 'ticket-1');
        $ceiling->waived('resale', '', '', 'ticket-2');

        self::assertSame([['sale.tax_free', 'ticket', 'ticket-2', null]], $statements->audits);
    }

    public function testACashierTaxFreeSaleNeedsAManagerSignature(): void
    {
        $statements = $this->statements();
        $ceiling = $this->ceiling($statements, $this->cashier());

        try {
            $ceiling->taxFree('bob', 'wrong-pass', 'ticket-1');
            self::fail('a wrong manager password signed a tax-free sale');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a second person has to sign this', $error->getMessage());
        }
        self::assertSame([], $statements->audits);
        self::assertContains('stall_override_record', $statements->calls);

        $ceiling->taxFree('bob', 'right-pass', 'ticket-1');
        self::assertSame([['sale.tax_free', 'ticket', 'ticket-1', 'bob']], $statements->audits);
        self::assertContains('stall_override_clear', $statements->calls);
    }

    public function testACashierDiscountAboveTheCeilingIsSignedThroughPriced(): void
    {
        $statements = $this->statements();
        $ceiling = $this->ceiling($statements, $this->cashier());

        $ceiling->priced('percent', 500, '', '', 'ticket-1');
        self::assertSame([['sale.discount', 'ticket', 'ticket-1', null]], $statements->audits);

        try {
            $ceiling->priced('amount', 1, 'bob', 'right-pass', 'ticket-2');
            self::fail('an amount discount above the manager ceiling was signed');
        } catch (DatabaseRefusal $error) {
            self::assertSame('that amount is above the ceiling', $error->getMessage());
        }
        self::assertCount(1, $statements->audits);
    }

    public function testATaxFreeWaiveByACashierIsSignedThroughWaived(): void
    {
        $statements = $this->statements();
        $ceiling = $this->ceiling($statements, $this->cashier());

        $ceiling->waived('resale', 'bob', 'right-pass', 'ticket-9');

        self::assertSame([['sale.tax_free', 'ticket', 'ticket-9', 'bob']], $statements->audits);
    }

    private function ceiling(Statements $statements, Session $session): SaleCeiling
    {
        $actor = new Actor($session);

        return new SaleCeiling(
            $statements,
            $actor,
            QuietAudit::journal($statements, $actor, $session),
            new Request('POST', '/', [], [], '', '', '127.0.0.1'),
        );
    }

    private function owner(): Session
    {
        $session = new BagSession();
        $session->set('actor_role', 'owner');
        $session->set('actor_username', 'ada');
        $session->set('actor_account', self::OWNER);
        $session->set('owner_name', 'ada');

        return $session;
    }

    private function cashier(): Session
    {
        $session = new BagSession();
        $session->set('actor_role', 'cashier');
        $session->set('actor_username', 'cal');
        $session->set('actor_account', self::CASHIER);
        $session->set('owner_name', 'Cal');
        $session->set('owner_slug', 'demo');
        $session->set('signed_in_at', (string) time());
        $session->set('last_seen_at', (string) time());

        return $session;
    }

    /**
     * A mall that needs a second signature: the cashier may give 10% off and no tax-free sale,
     * and manager bob may give any percent and one minor unit of tax.
     */
    private function statements(): CeilingStatements
    {
        $hash = password_hash('right-pass', PASSWORD_DEFAULT);
        self::assertNotFalse($hash);

        return new CeilingStatements($this->createStub(PDO::class), [
            self::CASHIER => ['discount_ceiling_bps' => 1000, 'tax_free_ceiling_minor' => 0],
            self::MANAGER => ['discount_ceiling_bps' => 0, 'tax_free_ceiling_minor' => 1],
        ], ['id' => self::MANAGER, 'username' => 'bob', 'password_hash' => $hash]);
    }
}
