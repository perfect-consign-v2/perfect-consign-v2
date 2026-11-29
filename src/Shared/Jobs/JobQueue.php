<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Jobs;

use PDO;
use PerfectConsign\Shared\Scalar\RowValue;

final class JobQueue
{
    public const OPEN_JOB = 'platform.job_open(job)';

    public const CLAIM = <<<'SQL'
        UPDATE platform.jobs AS job
        SET locked_by = ?, locked_at = clock_timestamp(), attempts = job.attempts + 1
        WHERE job.id = (
            SELECT waiting.id
            FROM platform.jobs AS waiting
            WHERE waiting.finished_at IS NULL
              AND waiting.run_at <= clock_timestamp()
              AND waiting.attempts < 5
              AND (waiting.locked_at IS NULL OR waiting.locked_at < clock_timestamp() - interval '15 minutes')
            ORDER BY waiting.run_at
            FOR UPDATE SKIP LOCKED
            LIMIT 1
        )
        RETURNING job.id, job.tenant, job.kind, job.payload::text AS payload, job.attempts
        SQL;

    /**
     * A worker that stopped during the fifth attempt leaves the job locked with no outcome. Once
     * that lease has run out the job is given up the same way finish() gives up a fifth failure
     * (finished, with an error, attempts at five), so platform.job_attention lists it as given up
     * and the operator is told. A job is never claimed a sixth time.
     */
    public const GIVE_UP_LOST = <<<'SQL'
        UPDATE platform.jobs
        SET finished_at = clock_timestamp(),
            locked_by = NULL,
            locked_at = NULL,
            error = 'the worker stopped during the last attempt'
        WHERE finished_at IS NULL
          AND attempts >= 5
          AND locked_at < clock_timestamp() - interval '15 minutes'
        SQL;

    public function enqueue(PDO $pdo, string $tenant, string $kind, string $date): void
    {
        $statement = $pdo->prepare(
            "INSERT INTO platform.jobs (tenant, kind, payload, run_at)
             VALUES (?, ?, jsonb_build_object('date', ?::text), clock_timestamp())
             ON CONFLICT (tenant, kind, (payload ->> 'date'))
             WHERE ((payload ->> 'letter') IS NULL AND (payload ->> 'mail') IS NULL) DO NOTHING"
        );
        $statement->execute([$tenant, $kind, $date]);
    }

    public function enqueueLetter(PDO $pdo, string $date, string $letterId): void
    {
        if (preg_match('/^\d{4}-\d{2}-\d{2}$/', $date) !== 1) {
            throw new \InvalidArgumentException('the letter has no day');
        }
        if (preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/', $letterId) !== 1) {
            throw new \InvalidArgumentException('the letter is missing');
        }
        $statement = $pdo->prepare('SELECT platform.enqueue_vendor_letter(?::date, ?::uuid)');
        $statement->execute([$date, $letterId]);
    }

    /**
     * @return array{id: string, tenant: string, kind: string, payload: string, attempts: int}|null
     */
    public function claim(PDO $pdo, string $worker): ?array
    {
        $pdo->beginTransaction();
        try {
            $pdo->prepare(self::GIVE_UP_LOST)->execute();
            $statement = $pdo->prepare(self::CLAIM);
            $statement->execute([$worker]);
            $row = $statement->fetch(PDO::FETCH_ASSOC);
            $pdo->commit();
        } catch (\Throwable $error) {
            if ($pdo->inTransaction()) {
                $pdo->rollBack();
            }
            throw $error;
        }
        if (!is_array($row)) {
            return null;
        }
        $id = $row['id'] ?? null;
        $tenant = $row['tenant'] ?? null;
        $kind = $row['kind'] ?? null;
        $payload = $row['payload'] ?? null;
        if (!is_string($id) || !is_string($tenant) || !is_string($kind) || !is_string($payload)) {
            throw new \RuntimeException('job claim returned a malformed row');
        }

        return [
            'id' => $id,
            'tenant' => $tenant,
            'kind' => $kind,
            'payload' => $payload,
            'attempts' => RowValue::integer($row['attempts'] ?? 0),
        ];
    }

    /**
     * Records the outcome of one claim. The update is fenced on the claimant and on the attempt it
     * claimed, so a worker whose lease ran out and whose job was claimed again cannot finish or
     * reschedule the job under the newer claim. Returns false when the claim was no longer this
     * worker's and nothing was recorded.
     */
    public function finish(PDO $pdo, string $id, string $worker, int $attempt, string $error): bool
    {
        if ($error === '') {
            $statement = $pdo->prepare(
                'UPDATE platform.jobs
                 SET finished_at = clock_timestamp(), locked_by = NULL, locked_at = NULL, error = NULL
                 WHERE id = ?::uuid AND locked_by = ? AND attempts = ? AND finished_at IS NULL'
            );
            $statement->execute([$id, $worker, $attempt]);

            return $statement->rowCount() === 1;
        }
        $statement = $pdo->prepare(
            "UPDATE platform.jobs
             SET locked_by = NULL,
                 locked_at = NULL,
                 error = ?,
                 finished_at = CASE WHEN attempts >= 5 THEN clock_timestamp() ELSE NULL END,
                 run_at = CASE
                     WHEN attempts >= 5 THEN run_at
                     ELSE clock_timestamp() + (attempts * interval '1 minute')
                 END
             WHERE id = ?::uuid AND locked_by = ? AND attempts = ? AND finished_at IS NULL"
        );
        $statement->execute([$error, $id, $worker, $attempt]);

        return $statement->rowCount() === 1;
    }

    public function overdue(PDO $pdo, ?string $tenant = null): int
    {
        if ($tenant !== null && preg_match('/^[a-z][a-z0-9-]{0,62}$/', $tenant) !== 1) {
            throw new \InvalidArgumentException('the mall is not a mall');
        }
        $statement = $pdo->prepare('SELECT platform.overdue_jobs(?::text)');
        if ($statement === false) {
            throw new \RuntimeException('job overdue count failed');
        }
        $statement->execute([$tenant]);

        return (int) $statement->fetchColumn();
    }
}
