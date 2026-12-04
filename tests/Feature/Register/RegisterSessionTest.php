<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Register;

use PerfectConsign\Feature\Register\RegisterSession;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Tests\Support\QuietAudit;
use PHPUnit\Framework\TestCase;

final class RegisterSessionTest extends TestCase
{
    public function testTheOpeningCountMustMatchTheTypedFloat(): void
    {
        $session = $this->session($this->createStub(Statements::class), $this->createStub(PostingFunctions::class));
        try {
            $session->open('reg', 'Ada', [100 => 1], 500);
            self::fail('a mismatched opening float was accepted');
        } catch (DatabaseRefusal $error) {
            self::assertSame('the bills and coins must add up to the opening float', $error->getMessage());
        }
    }

    public function testABlankInsertDoesNotOpen(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([]);
        $session = $this->session($statements, $this->createStub(PostingFunctions::class));
        try {
            $session->open('reg', 'Ada', [], 0);
            self::fail('an empty insert opened a register');
        } catch (DatabaseRefusal $error) {
            self::assertSame('the register did not open', $error->getMessage());
        }
    }

    public function testACashierNameIsRequired(): void
    {
        $session = $this->session($this->createStub(Statements::class), $this->createStub(PostingFunctions::class));
        try {
            $session->open('reg', '', [], 0);
            self::fail('a blank cashier was accepted');
        } catch (\InvalidArgumentException $error) {
            self::assertSame('a cashier name is required', $error->getMessage());
        }
        try {
            $session->open('reg', ' Ada', [], 0);
            self::fail('a padded cashier was accepted');
        } catch (\InvalidArgumentException $error) {
            self::assertSame('a cashier name is required', $error->getMessage());
        }
        try {
            $session->open('reg', str_repeat('A', 81), [], 0);
            self::fail('an 81 character cashier was accepted');
        } catch (\InvalidArgumentException $error) {
            self::assertSame('a cashier name is required', $error->getMessage());
        }
        $opened = $this->createStub(Statements::class);
        $opened->method('bound')->willReturn([['id' => 'sess']]);
        $opened->method('affected')->willReturn(1);
        self::assertSame('sess', $this->session($opened, $this->createStub(PostingFunctions::class))->open('reg', str_repeat('A', 80), [], 0));
    }

    public function testACloseAsksTheDatabaseWithTheCountAndConfirmation(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('affected')->willReturn(1);
        $asked = [];
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::once())->method('perform')->willReturnCallback(
            static function (string $date, string $call, array $values, ?callable $beforeCommit = null) use (&$asked): string {
                $asked = [$date, $call, $values];
                if ($beforeCommit !== null) {
                    $beforeCommit('sess');
                }

                return 'sess';
            },
        );

        self::assertSame('sess', $this->session($statements, $postings)->close('reg', [], 2000, 300, 0, true, '2026-10-10'));
        self::assertSame('2026-10-10', $asked[0]);
        self::assertSame('close_register(?::uuid, ?::jsonb, ?, ?, ?, ?::boolean, ?::date)', $asked[1]);
        self::assertSame('reg', $asked[2][0]);
        self::assertSame(2000, \PerfectConsign\Feature\Register\DenominationCount::total(json_decode((string) $asked[2][1], true)));
        self::assertSame([2000, 300, 0, 'true', '2026-10-10'], array_slice($asked[2], 2));
    }

    public function testADropAsksTheDatabase(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([['session_id' => 'sess']]);
        $statements->method('affected')->willReturn(1);
        $asked = [];
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::once())->method('post')->willReturnCallback(
            static function (string $date, string $call, array $values, ?string $session = null, ?string $check = null, ?int $tendered = null, ?callable $beforeCommit = null) use (&$asked): string {
                $asked = [$date, $call, $values];
                if ($beforeCommit !== null) {
                    $beforeCommit('journal');
                }

                return 'journal';
            },
        );

        $this->session($statements, $postings)->drop('reg', 100, '2026-10-10', str_repeat('ab', 16));
        self::assertSame(['2026-10-10', 'drop_cash(?::uuid, ?, ?::date, ?)', ['reg', 100, '2026-10-10', str_repeat('ab', 16)]], $asked);
    }

    private function session(Statements $statements, PostingFunctions $postings): RegisterSession
    {
        $statements->method('transaction')->willReturnCallback(static function (callable $work): void {
            $work();
        });

        return new RegisterSession($statements, $postings, QuietAudit::owner($statements));
    }
}
