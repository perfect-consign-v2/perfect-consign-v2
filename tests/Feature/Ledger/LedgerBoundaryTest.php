<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Ledger;

use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerPeriods;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Shared\Database\Statements;
use PDO;
use PDOStatement;
use PHPUnit\Framework\TestCase;

final class LedgerBoundaryTest extends TestCase
{
    public function testAnEmptyRoleAccountIsRefused(): void
    {
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('fetchColumn')->willReturn('');
        $pdo = $this->createStub(PDO::class);
        $pdo->method('prepare')->willReturn($statement);

        $this->expectException(DatabaseRefusal::class);
        $this->expectExceptionMessage('the chart has no cash account');
        $this->ledger($pdo)->roleAccount('cash');
    }

    public function testAMissingUuidQueryIsRefused(): void
    {
        $pdo = $this->createStub(PDO::class);
        $pdo->method('query')->willReturn(false);
        $this->expectException(DatabaseRefusal::class);
        $this->expectExceptionMessage('could not create an id');
        $this->ledger($pdo)->newId();
    }

    public function testABlankUuidIsRefused(): void
    {
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('fetchColumn')->willReturn(1);
        $pdo = $this->createStub(PDO::class);
        $pdo->method('query')->willReturn($statement);
        $this->expectException(DatabaseRefusal::class);
        $this->expectExceptionMessage('could not create an id');
        $this->ledger($pdo)->newId();
    }

    private function ledger(PDO $pdo): LedgerStore
    {
        return new LedgerStore($pdo, new Statements($pdo), new LedgerPeriods($pdo));
    }
}
