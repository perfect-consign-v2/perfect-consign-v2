<?php

declare(strict_types=1);

use PerfectConsign\Ledger\PostingFunctions;

/**
 * The demo loads post a store's history on the days it happened. Each posting
 * runs in a transaction that holds a replay. The demo connects as the
 * installer and acts as the store's poster; for the one statement that opens
 * the replay it steps back to the installer, which asks the platform
 * (platform.open_store_replay, demo and rehearsed stores only) to open it as
 * the store's owner, then returns to the poster. The web never has this door;
 * it cannot open a replay.
 */
final class ReplayPostings extends PostingFunctions
{
    public function __construct(private readonly PDO $connection, private readonly string $schema, private readonly string $role)
    {
        if (preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1 || preg_match('/^poster_[0-9a-f]{32}$/', $role) !== 1) {
            throw new InvalidArgumentException('refusing an unexpected schema or role');
        }
        parent::__construct($connection);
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
            $this->connection->prepare('SELECT platform.open_store_replay(?, ?)')->execute([$this->schema, 'demo load']);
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
