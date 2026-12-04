<?php

declare(strict_types=1);

use PerfectConsign\Ledger\PostingFunctions;

/**
 * The demo loads post a store's history on the days it happened. Each posting
 * runs in a transaction that holds a replay, opened by the schema owner (the
 * demo connects as the owner and acts as the store's poster): the role steps
 * back to the owner for that one statement, then returns to the poster. The
 * web never has this door; it cannot open a replay.
 */
final class ReplayPostings extends PostingFunctions
{
    private readonly string $replay;

    public function __construct(private readonly PDO $connection, string $schema, private readonly string $role)
    {
        if (preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1 || preg_match('/^poster_[0-9a-f]{32}$/', $role) !== 1) {
            throw new InvalidArgumentException('refusing an unexpected schema or role');
        }
        parent::__construct($connection);
        $this->replay = "SELECT {$schema}.open_replay('demo load') WHERE NOT EXISTS ("
            . "SELECT 1 FROM {$schema}.posting_backdates WHERE written_xid = pg_current_xact_id() AND kind = 'replay')";
    }

    /**
     * @param list<string|int|null> $values
     * @param (callable(string): void)|null $beforeCommit
     */
    public function post(string $call, array $values, ?callable $beforeCommit = null): string
    {
        return $this->replayed(fn (): string => parent::post($call, $values, $beforeCommit));
    }

    /**
     * @param list<string|int|null> $values
     * @param (callable(string): void)|null $beforeCommit
     */
    public function perform(string $call, array $values, ?callable $beforeCommit = null): string
    {
        return $this->replayed(fn (): string => parent::perform($call, $values, $beforeCommit));
    }

    /**
     * @param list<string|int|null> $values
     * @param (callable(?string): void)|null $beforeCommit
     */
    public function postOrNothing(string $call, array $values, ?callable $beforeCommit = null): ?string
    {
        return $this->replayed(fn (): ?string => parent::postOrNothing($call, $values, $beforeCommit));
    }

    /**
     * @param list<string|int|null> $values
     */
    public function postBatch(string $call, array $values): int
    {
        return $this->replayed(fn (): int => parent::postBatch($call, $values));
    }

    /**
     * @template T
     * @param callable(): T $work
     * @return T
     */
    private function replayed(callable $work): mixed
    {
        $own = !$this->connection->inTransaction();
        if ($own) {
            $this->connection->beginTransaction();
        }
        try {
            $this->connection->exec('RESET ROLE');
            $this->connection->query($this->replay);
            $this->connection->exec('SET ROLE ' . $this->role);
            $result = $work();
            if ($own) {
                $this->connection->exec('SET CONSTRAINTS ALL IMMEDIATE');
                $this->connection->commit();
            }

            return $result;
        } catch (Throwable $error) {
            if ($own && $this->connection->inTransaction()) {
                $this->connection->rollBack();
            }
            throw $error;
        }
    }
}
