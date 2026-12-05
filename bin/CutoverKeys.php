<?php

declare(strict_types=1);

/**
 * Records which PC1 record became which PC2 record (cutover_source_keys).
 * Keys are gathered as records are made and written at the end of the load
 * day that made them, as the schema owner; the web cannot write them.
 */
final class CutoverKeys
{
    /** @var list<array{0: string, 1: string, 2: string, 3: string}> */
    private array $pending = [];

    public function __construct(private readonly PDO $pdo)
    {
    }

    public function add(string $sourceTable, string $sourceId, string $targetTable, string $targetId): void
    {
        if ($targetId === '') {
            throw new RuntimeException('PC1 ' . $sourceTable . ' ' . $sourceId . ' was not made in PC2');
        }
        $this->pending[] = [$sourceTable, $sourceId, $targetTable, $targetId];
    }

    /**
     * Writes the keys gathered in the current load day.
     */
    public function flush(CutoverDays $days): void
    {
        if ($this->pending === []) {
            return;
        }
        $pending = $this->pending;
        $days->asOwner(function () use ($pending): void {
            foreach (array_chunk($pending, 500) as $chunk) {
                $values = implode(', ', array_fill(0, count($chunk), '(?, ?, ?, ?::uuid)'));
                $insert = $this->pdo->prepare(
                    'INSERT INTO cutover_source_keys (source_table, source_id, target_table, target_id) VALUES ' . $values
                );
                $insert->execute(array_merge(...$chunk));
            }
        });
        $this->pending = [];
    }
}
