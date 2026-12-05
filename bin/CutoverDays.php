<?php

declare(strict_types=1);

use PerfectConsign\Shared\Tenant\TenantRecord;

/**
 * The cutover load's transactions. Each PC1 event is loaded in one
 * transaction that first opens its load day (open_load_day, schema owner
 * only): while it lasts the store's "today" is that day and its postings may
 * carry it, and the event's work runs as the store's poster, as the web does.
 * The connection is the installer's; it never holds the poster outside a
 * transaction, and an event that fails is rolled back whole.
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
            $this->owner();
            $open = $this->pdo->prepare('SELECT ' . $this->schema . '.open_load_day(?::date, ?)');
            $open->execute([$day, $reason]);
            $this->poster();
            $result = $work();
            $this->pdo->exec('SET CONSTRAINTS ALL IMMEDIATE');
            $this->owner();
            $this->pdo->commit();

            return $result;
        } catch (Throwable $error) {
            if ($this->pdo->inTransaction()) {
                $this->pdo->rollBack();
            }
            $this->owner();
            throw new CutoverRefusal($day, $reason, $error);
        }
    }

    /**
     * Runs $work as the schema owner inside the current load day, for the
     * load's own records (cutover_source_keys), then returns to the poster.
     *
     * @template T
     * @param callable(): T $work
     * @return T
     */
    public function asOwner(callable $work): mixed
    {
        if (!$this->pdo->inTransaction()) {
            throw new LogicException('the load writes its own records only inside a load day');
        }
        $this->owner();
        try {
            return $work();
        } finally {
            $this->poster();
        }
    }

    private function owner(): void
    {
        $this->pdo->exec('RESET ROLE');
        $this->pdo->exec('SET search_path TO ' . $this->schema . ', pg_catalog, extensions');
    }

    private function poster(): void
    {
        $this->pdo->exec('SET ROLE ' . $this->role);
        $this->pdo->exec('SET search_path TO ' . $this->schema . ', pg_catalog, extensions');
    }
}
