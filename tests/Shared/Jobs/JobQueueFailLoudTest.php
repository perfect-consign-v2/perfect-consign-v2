<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Jobs;

use InvalidArgumentException;
use PDO;
use PDOStatement;
use PerfectConsign\Shared\Jobs\JobQueue;
use PHPUnit\Framework\TestCase;
use RuntimeException;

final class JobQueueFailLoudTest extends TestCase
{
    public function testOverdueQueryFailureThrows(): void
    {
        $pdo = $this->createStub(PDO::class);
        $pdo->method('prepare')->willReturn(false);

        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('job overdue count failed');
        (new JobQueue())->overdue($pdo);
    }

    public function testOverdueRefusesABadMall(): void
    {
        $pdo = $this->createMock(PDO::class);
        $pdo->expects($this->never())->method('query');
        $pdo->expects($this->never())->method('prepare');

        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('the mall is not a mall');
        (new JobQueue())->overdue($pdo, 'Not A Mall');
    }

    public function testAFinishIsFencedOnTheClaimantAndItsAttempt(): void
    {
        foreach (['', 'smtp send failed'] as $error) {
            foreach ([1 => true, 0 => false] as $rows => $recorded) {
                $statement = $this->createMock(PDOStatement::class);
                $expected = $error === '' ? ['job-1', 'worker-1', 3] : [$error, 'job-1', 'worker-1', 3];
                $statement->expects($this->once())->method('execute')->with($expected)->willReturn(true);
                $statement->method('rowCount')->willReturn($rows);
                $pdo = $this->createMock(PDO::class);
                $pdo->expects($this->once())->method('prepare')
                    ->with($this->stringContains('AND locked_by = ? AND attempts = ? AND finished_at IS NULL'))
                    ->willReturn($statement);
                self::assertSame($recorded, (new JobQueue())->finish($pdo, 'job-1', 'worker-1', 3, $error));
            }
        }
    }

    public function testAClaimGivesUpLostLastAttemptsAndNeverClaimsASixth(): void
    {
        self::assertStringContainsString('AND waiting.attempts < 5', JobQueue::CLAIM);
        self::assertStringContainsString('AND attempts >= 5', JobQueue::GIVE_UP_LOST);
        $prepared = [];
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('execute')->willReturn(true);
        $statement->method('fetch')->willReturn(false);
        $pdo = $this->createStub(PDO::class);
        $pdo->method('beginTransaction')->willReturn(true);
        $pdo->method('commit')->willReturn(true);
        $pdo->method('prepare')->willReturnCallback(static function (string $sql) use (&$prepared, $statement): PDOStatement {
            $prepared[] = $sql;

            return $statement;
        });
        self::assertNull((new JobQueue())->claim($pdo, 'worker-1'));
        self::assertSame([JobQueue::GIVE_UP_LOST, JobQueue::CLAIM], $prepared);
    }

    public function testMalformedClaimRowThrows(): void
    {
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('execute')->willReturn(true);
        $statement->method('fetch')->willReturn([
            'id' => 1,
            'tenant' => 'mall',
            'kind' => 'reconcile-reports',
            'payload' => '{}',
            'attempts' => 1,
        ]);
        $pdo = $this->createStub(PDO::class);
        $pdo->method('beginTransaction')->willReturn(true);
        $pdo->method('commit')->willReturn(true);
        $pdo->method('inTransaction')->willReturn(false);
        $pdo->method('prepare')->willReturn($statement);

        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('job claim returned a malformed row');
        (new JobQueue())->claim($pdo, 'worker-1');
    }
}
