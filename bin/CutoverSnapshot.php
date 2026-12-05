<?php

declare(strict_types=1);

/**
 * One copy of a PC1 store, as bin/cutover-extract.php wrote it, read back for
 * the rebuild. Every file is checked against the manifest (row count and
 * SHA-256) before any row is used, so a damaged or edited copy stops the
 * rebuild rather than loading part of a store.
 */
final class CutoverSnapshot
{
    /** @var array<string, list<array<string, mixed>>> */
    private array $tables = [];

    /** @var array<string, mixed> */
    private array $manifest;

    private function __construct(private readonly string $directory)
    {
        $text = file_get_contents($directory . '/manifest.json');
        if ($text === false) {
            throw new RuntimeException('the copy has no manifest.json: ' . $directory);
        }
        $manifest = json_decode($text, true, 64, JSON_THROW_ON_ERROR);
        if (!is_array($manifest) || !is_array($manifest['tables'] ?? null)) {
            throw new RuntimeException('the manifest in ' . $directory . ' could not be read');
        }
        /** @var array<string, mixed> $manifest */
        $this->manifest = $manifest;
    }

    /**
     * The newest complete copy of the PC1 store under var/cutover/<slug>/.
     */
    public static function latest(string $root, string $pc1Slug): self
    {
        if (preg_match('/^[a-z][a-z0-9-]{0,62}$/', $pc1Slug) !== 1) {
            throw new RuntimeException('that is not a PC1 store name');
        }
        $found = glob($root . '/var/cutover/' . $pc1Slug . '/snapshot-*/manifest.json') ?: [];
        if ($found === []) {
            throw new RuntimeException('there is no copy of ' . $pc1Slug . ' under var/cutover; run bin/cutover-extract.php first');
        }
        sort($found);

        return self::open(dirname((string) end($found)));
    }

    public static function open(string $directory): self
    {
        $snapshot = new self(rtrim($directory, '/\\'));
        $snapshot->verify();

        return $snapshot;
    }

    public function directory(): string
    {
        return $this->directory;
    }

    public function schema(): string
    {
        $schema = $this->manifest['pc1_schema'] ?? null;
        if (!is_string($schema) || preg_match('/^tenant_[0-9a-f_]{32,40}$/', $schema) !== 1) {
            throw new RuntimeException('the manifest names no PC1 store schema');
        }

        return $schema;
    }

    public function readAt(): string
    {
        $at = $this->manifest['read_at'] ?? null;

        return is_string($at) ? $at : '';
    }

    /**
     * The rows of one of the store's own tables (by its PC1 name, without the
     * schema), or of a public table when $public is true.
     *
     * @return list<array<string, mixed>>
     */
    public function rows(string $table, bool $public = false): array
    {
        $key = ($public ? 'public' : $this->schema()) . '.' . $table;
        if (!array_key_exists($key, $this->tables)) {
            $this->tables[$key] = $this->load($key);
        }

        return $this->tables[$key];
    }

    /**
     * Rows of a table keyed by one column, which must be unique.
     *
     * @return array<string, array<string, mixed>>
     */
    public function byKey(string $table, string $column, bool $public = false): array
    {
        $keyed = [];
        foreach ($this->rows($table, $public) as $row) {
            $value = $row[$column] ?? null;
            if (!is_string($value) || $value === '' || isset($keyed[$value])) {
                throw new RuntimeException('PC1 ' . $table . '.' . $column . ' is not a unique key');
            }
            $keyed[$value] = $row;
        }

        return $keyed;
    }

    private function verify(): void
    {
        $tables = $this->manifest['tables'];
        if (!is_array($tables) || $tables === []) {
            throw new RuntimeException('the manifest lists no tables');
        }
        foreach ($tables as $key => $table) {
            if (!is_string($key) || !is_array($table) || !is_string($table['file'] ?? null) || !is_string($table['sha256'] ?? null) || !is_int($table['rows'] ?? null)) {
                throw new RuntimeException('the manifest entry for ' . (is_string($key) ? $key : '?') . ' could not be read');
            }
            if (preg_match('#^tables/[a-z0-9_]+\.[a-z0-9_]+\.ndjson$#', $table['file']) !== 1) {
                throw new RuntimeException('the manifest names an unexpected file: ' . $table['file']);
            }
            $path = $this->directory . '/' . $table['file'];
            $hash = hash_file('sha256', $path);
            if ($hash === false || !hash_equals($table['sha256'], $hash)) {
                throw new RuntimeException('the copy of ' . $key . ' does not match its manifest; take a new copy');
            }
        }
    }

    /**
     * @return list<array<string, mixed>>
     */
    private function load(string $key): array
    {
        $tables = $this->manifest['tables'];
        $entry = is_array($tables) ? ($tables[$key] ?? null) : null;
        if (!is_array($entry) || !is_string($entry['file'] ?? null) || !is_int($entry['rows'] ?? null)) {
            throw new RuntimeException('the copy has no table ' . $key);
        }
        $handle = fopen($this->directory . '/' . $entry['file'], 'rb');
        if ($handle === false) {
            throw new RuntimeException('could not read ' . $entry['file']);
        }
        $rows = [];
        try {
            while (($line = fgets($handle)) !== false) {
                $line = rtrim($line, "\n");
                if ($line === '') {
                    continue;
                }
                $row = json_decode($line, true, 64, JSON_THROW_ON_ERROR);
                if (!is_array($row)) {
                    throw new RuntimeException('a row of ' . $key . ' is not an object');
                }
                /** @var array<string, mixed> $row */
                $rows[] = $row;
            }
        } finally {
            fclose($handle);
        }
        if (count($rows) !== $entry['rows']) {
            throw new RuntimeException('the copy of ' . $key . ' has ' . count($rows) . ' rows, not ' . $entry['rows']);
        }

        return $rows;
    }
}
