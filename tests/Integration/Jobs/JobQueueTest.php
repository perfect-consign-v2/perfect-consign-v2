<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Integration\Jobs;

use PDO;
use PerfectConsign\Feature\Dev\LocalAdmin;
use PerfectConsign\Shared\Jobs\JobQueue;
use PerfectConsign\Shared\Mail\MailOutbox;
use PerfectConsign\Shared\Tenant\TenantRecord;
use PerfectConsign\Tests\Support\ProbeMall;
use PHPUnit\Framework\TestCase;

final class JobQueueTest extends TestCase
{
    public function testTheSameDayIsEnqueuedOnce(): void
    {
        ProbeMall::ensure(dirname(__DIR__, 3));
        $pdo = LocalAdmin::open()->pdo();
        $queue = new JobQueue();
        $queue->enqueue($pdo, 'mall', 'reconcile-reports', '2099-01-01');
        $queue->enqueue($pdo, 'mall', 'reconcile-reports', '2099-01-01');
        $count = $pdo->prepare(
            "SELECT count(*) FROM platform.jobs
             WHERE tenant = ? AND kind = 'reconcile-reports' AND payload ->> 'date' = '2099-01-01'"
        );
        $count->execute(['mall']);
        self::assertSame(1, (int) $count->fetchColumn());
        $done = $pdo->prepare(
            "DELETE FROM platform.jobs
             WHERE tenant = ? AND kind = 'reconcile-reports' AND payload ->> 'date' = '2099-01-01'"
        );
        $done->execute(['mall']);
    }

    public function testALetterIsEnqueuedOnce(): void
    {
        ProbeMall::ensure(dirname(__DIR__, 3));
        $pdo = LocalAdmin::open()->pdo();
        $schemaStatement = $pdo->prepare('SELECT schema_name FROM platform.tenants WHERE slug = ?');
        $schemaStatement->execute([ProbeMall::SLUG]);
        $schema = $schemaStatement->fetchColumn();
        self::assertIsString($schema);
        $role = TenantRecord::roleFor(ProbeMall::SLUG, $schema);
        $pdo->exec('SET search_path TO ' . $schema . ', pg_catalog, extensions');
        $pdo->exec('SET ROLE ' . $role);
        $queue = new JobQueue();
        $letter = '01900000-0000-7000-8000-00000000c201';
        $queue->enqueueLetter($pdo, '2099-06-01', $letter);
        $queue->enqueueLetter($pdo, '2099-06-02', $letter);
        $pdo->exec('RESET ROLE');
        $count = $pdo->prepare(
            "SELECT count(*) FROM platform.jobs
             WHERE tenant = ? AND kind = 'vendor-letter' AND payload ->> 'letter' = ?"
        );
        $count->execute([ProbeMall::SLUG, $letter]);
        self::assertSame(1, (int) $count->fetchColumn());
        $done = $pdo->prepare(
            "DELETE FROM platform.jobs
             WHERE tenant = ? AND kind = 'vendor-letter' AND payload ->> 'letter' = ?"
        );
        $done->execute([ProbeMall::SLUG, $letter]);
    }

    public function testOverdueIsThisMallAndMailThatAlreadyLeftDoesNotCount(): void
    {
        ProbeMall::ensure(dirname(__DIR__, 3));
        $pdo = LocalAdmin::open()->pdo();
        $queue = new JobQueue();
        $mailId = null;
        $clear = $pdo->prepare(
            "DELETE FROM platform.jobs
             WHERE tenant = 'mall' AND kind = 'reconcile-reports' AND payload ->> 'date' = '2099-02-02'"
        );
        $clear->execute();
        try {
            $mall = $queue->overdue($pdo, 'mall');
            $probe = $queue->overdue($pdo, ProbeMall::SLUG);
            $queue->enqueue($pdo, 'mall', 'reconcile-reports', '2099-02-02');
            $this->age($pdo, 'mall', 'reconcile-reports', '2099-02-02');
            self::assertSame($mall + 1, $queue->overdue($pdo, 'mall'));
            self::assertSame($probe, $queue->overdue($pdo, ProbeMall::SLUG));
            $mailId = (new MailOutbox($pdo))->file(
                'platform',
                MailOutbox::MAILBOX_PLATFORM,
                'queue probe',
                'queue-probe@example.test',
                'Queue probe',
                'Body',
            );
            $this->ageMail($pdo, $mailId);
            $platform = $queue->overdue($pdo, 'platform');
            self::assertGreaterThan(0, $platform);
            self::assertSame($mall + 1, $queue->overdue($pdo, 'mall'));
            (new MailOutbox($pdo))->markSent($mailId);
            self::assertSame($platform - 1, $queue->overdue($pdo, 'platform'));
        } finally {
            $done = $pdo->prepare(
                "DELETE FROM platform.jobs
                 WHERE tenant = 'mall' AND kind = 'reconcile-reports' AND payload ->> 'date' = '2099-02-02'"
            );
            $done->execute();
            if (is_string($mailId)) {
                $job = $pdo->prepare(
                    "DELETE FROM platform.jobs
                     WHERE tenant = 'platform' AND kind = 'outbound-mail' AND payload ->> 'mail' = ?"
                );
                $job->execute([$mailId]);
                $mail = $pdo->prepare('DELETE FROM platform.mail_outbox WHERE id = ?::uuid');
                $mail->execute([$mailId]);
            }
        }
    }

    public function testAStaleClaimantCannotFinishAJobClaimedAgain(): void
    {
        ProbeMall::ensure(dirname(__DIR__, 3));
        $pdo = LocalAdmin::open()->pdo();
        $queue = new JobQueue();
        $insert = $pdo->prepare(
            "INSERT INTO platform.jobs (tenant, kind, payload, run_at, attempts, locked_by, locked_at)
             VALUES (?, 'reconcile-reports', jsonb_build_object('date', '2099-03-03'::text), clock_timestamp() + interval '1 day', 2, 'worker-b', clock_timestamp())
             RETURNING id::text"
        );
        $insert->execute([ProbeMall::SLUG]);
        $id = $insert->fetchColumn();
        self::assertIsString($id);
        try {
            self::assertFalse($queue->finish($pdo, $id, 'worker-a', 1, ''));
            self::assertFalse($queue->finish($pdo, $id, 'worker-b', 1, 'smtp send failed'));
            self::assertFalse($queue->finish($pdo, $id, 'worker-a', 2, ''));
            $row = $this->job($pdo, $id);
            self::assertSame('worker-b', $row['locked_by']);
            self::assertNull($row['finished_at']);
            self::assertTrue($queue->finish($pdo, $id, 'worker-b', 2, ''));
            self::assertNotNull($this->job($pdo, $id)['finished_at']);
            self::assertFalse($queue->finish($pdo, $id, 'worker-b', 2, ''));
        } finally {
            $pdo->prepare('DELETE FROM platform.jobs WHERE id = ?::uuid')->execute([$id]);
        }
    }

    public function testALostFifthAttemptIsGivenUpAndNeverClaimedASixthTime(): void
    {
        ProbeMall::ensure(dirname(__DIR__, 3));
        $pdo = LocalAdmin::open()->pdo();
        $insert = $pdo->prepare(
            "INSERT INTO platform.jobs (tenant, kind, payload, run_at, attempts, locked_by, locked_at)
             VALUES (?, 'reconcile-reports', jsonb_build_object('date', '2099-04-04'::text), clock_timestamp() - interval '2 hours', 5, 'worker-gone', clock_timestamp() - interval '1 hour')
             RETURNING id::text"
        );
        $insert->execute([ProbeMall::SLUG]);
        $id = $insert->fetchColumn();
        self::assertIsString($id);
        try {
            $pdo->prepare(JobQueue::GIVE_UP_LOST)->execute();
            $row = $this->job($pdo, $id);
            self::assertNotNull($row['finished_at']);
            self::assertNull($row['locked_by']);
            self::assertSame(5, (int) $row['attempts']);
            self::assertSame('the worker stopped during the last attempt', $row['error']);
            $given = $pdo->prepare("SELECT count(*) FROM platform.job_attention('given_up') WHERE id = ?");
            $given->execute([$id]);
            self::assertSame(1, (int) $given->fetchColumn());

            $pdo->prepare('UPDATE platform.jobs SET finished_at = NULL, error = NULL, locked_at = NULL, locked_by = NULL WHERE id = ?::uuid')
                ->execute([$id]);
            $claim = $pdo->prepare(
                str_replace('WHERE waiting.finished_at IS NULL', 'WHERE waiting.id = ?::uuid AND waiting.finished_at IS NULL', JobQueue::CLAIM)
            );
            $claim->execute(['worker-new', $id]);
            self::assertFalse($claim->fetch(PDO::FETCH_ASSOC));
        } finally {
            $pdo->prepare('DELETE FROM platform.jobs WHERE id = ?::uuid')->execute([$id]);
        }
    }

    /**
     * @return array<string, mixed>
     */
    private function job(PDO $pdo, string $id): array
    {
        $statement = $pdo->prepare(
            'SELECT locked_by, attempts, finished_at::text AS finished_at, error FROM platform.jobs WHERE id = ?::uuid'
        );
        $statement->execute([$id]);
        $row = $statement->fetch(PDO::FETCH_ASSOC);
        self::assertIsArray($row);

        return $row;
    }

    private function age(PDO $pdo, string $tenant, string $kind, string $date): void
    {
        $statement = $pdo->prepare(
            "UPDATE platform.jobs
             SET run_at = clock_timestamp() - interval '1 hour'
             WHERE tenant = ? AND kind = ? AND payload ->> 'date' = ?"
        );
        $statement->execute([$tenant, $kind, $date]);
    }

    private function ageMail(PDO $pdo, string $mailId): void
    {
        $statement = $pdo->prepare(
            "UPDATE platform.jobs
             SET run_at = clock_timestamp() - interval '1 hour'
             WHERE tenant = 'platform' AND kind = 'outbound-mail' AND payload ->> 'mail' = ?"
        );
        $statement->execute([$mailId]);
    }
}
