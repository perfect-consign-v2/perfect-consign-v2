<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Jobs;

use PDO;
use PDOStatement;
use PerfectConsign\Shared\Jobs\JobAttention;
use PerfectConsign\Shared\Jobs\JobDispatch;
use PerfectConsign\Shared\Jobs\JobQueue;
use PerfectConsign\Shared\Jobs\JobRunner;
use PerfectConsign\Shared\Jobs\JobSchedule;
use PerfectConsign\Shared\Jobs\WorkerRuns;
use PerfectConsign\Shared\Mail\GmailSender;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\PlatformMailbox;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PHPUnit\Framework\TestCase;
use Psr\Log\AbstractLogger;
use Psr\Log\NullLogger;

final class JobRunnerLeaseTest extends TestCase
{
    public function testAWorkerWhoseLeaseWasTakenRecordsNothingAndSaysSo(): void
    {
        $claims = 0;
        $finishes = [];
        $pdo = $this->createStub(PDO::class);
        $pdo->method('beginTransaction')->willReturn(true);
        $pdo->method('commit')->willReturn(true);
        $pdo->method('exec')->willReturn(0);
        $pdo->method('query')->willReturnCallback(fn (string $sql): PDOStatement => $this->statement([], 0, 1));
        $pdo->method('prepare')->willReturnCallback(function (string $sql) use (&$claims, &$finishes): PDOStatement {
            if ($sql === JobQueue::CLAIM) {
                $claims++;

                return $this->statement($claims === 1 ? [[
                    'id' => '01900000-0000-7000-8000-000000000001',
                    'tenant' => 'platform',
                    'kind' => 'assess-late-fees',
                    'payload' => '{}',
                    'attempts' => 2,
                ]] : [], 0, 1);
            }
            if (str_contains($sql, 'AND locked_by = ? AND attempts = ?')) {
                $finishes[] = $sql;

                return $this->statement([], 0, 0);
            }

            return $this->statement([], 0, 1);
        });
        $log = new class extends AbstractLogger {
            /** @var list<array{string, array<mixed>}> */
            public array $errors = [];

            public function log($level, string|\Stringable $message, array $context = []): void
            {
                $this->errors[] = [(string) $message, $context];
            }
        };
        $quiet = new NullLogger();
        $notices = new PlatformOperatorNotice($quiet);
        $mail = new OutboundMail($quiet);
        $runner = new JobRunner(
            $pdo,
            new JobQueue(),
            $log,
            new JobSchedule($pdo, new JobQueue(), $quiet),
            (new \ReflectionClass(JobDispatch::class))->newInstanceWithoutConstructor(),
            new WorkerRuns($pdo),
            new JobAttention($pdo, $mail, new PlatformMailbox($mail, new GmailSender($notices, $quiet), $notices), $notices),
        );

        $runner->pass('worker-1');

        self::assertSame(2, $claims);
        self::assertCount(1, $finishes);
        $lost = array_values(array_filter(
            $log->errors,
            static fn (array $entry): bool => $entry[0] === 'job lease was lost before it finished',
        ));
        self::assertCount(1, $lost);
        self::assertSame(2, $lost[0][1]['attempt']);
        self::assertSame('platform jobs are mail, the ban summary, signups, or sign-ins', $lost[0][1]['error']);
    }

    /**
     * @param list<array<string, mixed>> $rows
     */
    private function statement(array $rows, mixed $column, int $count): PDOStatement
    {
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('execute')->willReturn(true);
        $statement->method('fetch')->willReturnOnConsecutiveCalls(...[...$rows, false]);
        $statement->method('fetchColumn')->willReturn($column);
        $statement->method('rowCount')->willReturn($count);

        return $statement;
    }
}
