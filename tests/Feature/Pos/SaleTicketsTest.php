<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Pos;

use PerfectConsign\Feature\Pos\SaleTickets;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Database\Statements;
use PHPUnit\Framework\TestCase;

/**
 * SaleTickets only names the tenders; post_sale checks them, as
 * sql/prove_post_sale.sql shows.
 */
final class SaleTicketsTest extends TestCase
{
    public function testEachDebitIsSentAsItsRole(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('rows')->willReturn([
            ['account_id' => 'acct-cash', 'role' => 'cash'],
            ['account_id' => 'acct-gift', 'role' => 'gift_card'],
            ['account_id' => 'acct-payable', 'role' => 'vendor_payable'],
            ['account_id' => 'acct-layaway', 'role' => 'layaway_deposit'],
        ]);
        $tickets = new SaleTickets($statements);

        self::assertSame(
            '[{"role":"cash","amount":500,"ref":null},{"role":"gift_card","amount":200,"ref":"stored-1"},{"role":"vendor_draw","amount":100,"ref":"vendor-1"}]',
            $tickets->tendered([
                ['account_id' => 'acct-cash', 'debit' => 500, 'credit' => 0, 'subledger_type' => null, 'subledger_ref' => null],
                ['account_id' => 'acct-gift', 'debit' => 200, 'credit' => 0, 'subledger_type' => 'gift_card', 'subledger_ref' => 'stored-1'],
                ['account_id' => 'acct-payable', 'debit' => 100, 'credit' => 0, 'subledger_type' => 'vendor', 'subledger_ref' => 'vendor-1'],
                ['account_id' => 'acct-layaway', 'debit' => 300, 'credit' => 0, 'subledger_type' => 'ticket', 'subledger_ref' => 'ticket-1'],
                ['account_id' => 'acct-cash', 'debit' => 0, 'credit' => 9, 'subledger_type' => null, 'subledger_ref' => null],
            ]),
        );
    }

    public function testAnAccountWithNoRoleIsRefused(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('rows')->willReturn([]);
        try {
            (new SaleTickets($statements))->tendered([
                ['account_id' => 'acct-other', 'debit' => 1, 'credit' => 0, 'subledger_type' => null, 'subledger_ref' => null],
            ]);
            self::fail('an account with no role was sent as a tender');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a sale debits each tender once', $error->getMessage());
        }
    }

    public function testFreshAndPostedReadTheJournal(): void
    {
        $found = $this->createStub(Statements::class);
        $found->method('bound')->willReturn([['id' => 'journal-1']]);
        $none = $this->createStub(Statements::class);
        $none->method('bound')->willReturn([]);

        self::assertTrue((new SaleTickets($found))->fresh('journal-1'));
        self::assertFalse((new SaleTickets($none))->fresh('journal-1'));
        self::assertSame('journal-1', (new SaleTickets($found))->posted('sale:t'));
        self::assertNull((new SaleTickets($none))->posted('sale:t'));
    }
}
