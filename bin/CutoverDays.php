<?php

declare(strict_types=1);

use PerfectConsign\Shared\Tenant\TenantRecord;

/**
 * The cutover load's transactions. Each PC1 event is loaded in one
 * transaction that first opens its load day: the installer asks the platform
 * (platform.open_store_load_day, a store being rehearsed only) to run the
 * store's open_load_day as its owner. While the transaction lasts the store's
 * "today" is that day and its postings may carry it, and the event's work runs
 * as the store's poster, as the web does. The connection is the installer's;
 * it never holds the poster outside a transaction, and an event that fails is
 * rolled back whole.
 */
final class CutoverDays
{
    private readonly string $role;

    public function __construct(private readonly PDO $pdo, private readonly string $schema)
    {
        $this->role = TenantRecord::roleFor($schema);
        if (preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1) {
            throw new InvalidArgumentException('refusing an unexpected schema');
        }
    }

    public function schema(): string
    {
        return $this->schema;
    }

    /**
     * Runs $work as the store's poster inside one transaction whose business
     * date is $day.
     *
     * @template T
     * @param callable(): T $work
     * @return T
     */
    public function on(string $day, string $reason, callable $work): mixed
    {
        if (preg_match('/^\d{4}-\d{2}-\d{2}$/', $day) !== 1) {
            throw new InvalidArgumentException('a load day is a date');
        }
        if ($this->pdo->inTransaction()) {
            throw new LogicException('a load day starts its own transaction');
        }
        $this->pdo->beginTransaction();
        try {
            // One round trip: back to the installer, open the day, on as the
            // poster (the store's database can be far away).
            $this->pdo->exec(
                'RESET ROLE; ' . $this->path()
                . '; SELECT platform.open_store_load_day(' . $this->pdo->quote($this->schema) . ', '
                . $this->pdo->quote($day) . '::date, ' . $this->pdo->quote($reason) . '); SET ROLE ' . $this->role
            );
            $result = $work();
            $this->pdo->exec('SET CONSTRAINTS ALL IMMEDIATE; RESET ROLE');
        } catch (Throwable $error) {
            $this->pdo->rollBack();
            $this->pdo->exec('RESET ROLE');
            throw new CutoverRefusal($day, $reason, $error);
        }
        try {
            $this->pdo->commit();
        } catch (Throwable $error) {
            throw new CutoverRefusal($day, $reason, $error);
        }

        return $result;
    }

    /**
     * Records, inside the current load day, which PC1 records became which
     * store records (the store's cutover_source_keys, which the web cannot
     * write), through platform.record_cutover_keys; then returns to the poster.
     *
     * @param list<array{0: string, 1: string, 2: string, 3: string}> $keys
     */
    public function recordKeys(array $keys): void
    {
        if (!$this->pdo->inTransaction()) {
            throw new LogicException('the load writes its own records only inside a load day');
        }
        foreach (array_chunk($keys, 500) as $chunk) {
            $rows = array_map(
                static fn (array $key): array => [
                    'source_table' => $key[0],
                    'source_id' => $key[1],
                    'target_table' => $key[2],
                    'target_id' => $key[3],
                ],
                $chunk
            );
            // One round trip: to the installer, record, back to the poster.
            $this->pdo->exec(
                'RESET ROLE; SELECT platform.record_cutover_keys(' . $this->pdo->quote($this->schema) . ', '
                . $this->pdo->quote(json_encode($rows, JSON_THROW_ON_ERROR)) . '::jsonb); SET ROLE ' . $this->role
            );
        }
    }

    /**
     * The store's schema first. Set with each load day's first statement; a
     * role change keeps it.
     */
    private function path(): string
    {
        return 'SET search_path TO ' . $this->schema . ', pg_catalog, extensions';
    }
}
