<?php

declare(strict_types=1);

/**
 * Copies one PC1 store, complete, for its move to PC2 (docs/business-rules.md,
 * Moving a store from PC1; plan claude/plan-2026-12-03-becca-cutover.md, P1).
 *
 *   php bin/cutover-extract.php beccas-bargains
 *
 * Every table in the store's own PC1 schema is copied whole: every row, every
 * column, exactly as PC1 stores it (one JSON object per row). The store's row
 * in public.tenants is copied whole, settings included. Every other table in
 * PC1's public schema that ties its rows to a store by tenant_id gives up this
 * store's rows, whole. A public table with no such column gives up the rows
 * that a copied row points to by foreign key (the store's staff in
 * public.users, their public.roles), and only those, followed until nothing
 * new is pointed to; the manifest names each such table's keys and the public
 * tables that gave up nothing, because their rows belong to no one store.
 *
 * It reads PC1 through the read-only login in .env (PC1_RO_HOST, PC1_RO_PORT,
 * PC1_RO_DATABASE, PC1_RO_USER, PC1_RO_PASSWORD), over TLS, inside one
 * REPEATABLE READ READ ONLY transaction with default_transaction_read_only on,
 * so the whole copy is one moment of PC1. It writes a new folder,
 * var/cutover/<pc1 slug>/snapshot-<UTC time>/, never over an old one, holding
 * manifest.json (each table's columns, keys, checks, row count, file and
 * SHA-256) and one file per table. The copy holds names, addresses, phone
 * numbers and password hashes: it stays out of git (var/) and is written for
 * its owner only. The password is never printed.
 */

require_once __DIR__ . '/load-env.php';

/**
 * Copies the store into $directory, which must not exist yet, and returns the
 * manifest it wrote.
 *
 * @return array<string, mixed>
 */
function cutoverExtract(PDO $pdo, string $slug, string $directory, string $publicSchema = 'public'): array
{
    cutoverIdentifier($publicSchema);
    if (file_exists($directory)) {
        throw new RuntimeException('refusing to write over ' . $directory);
    }
    $pdo->exec('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
    try {
        // The same row always copies the same way, whatever computer reads it:
        // times in UTC, dates in ISO order, floats to their last digit.
        $pdo->exec("SET LOCAL TimeZone = 'UTC'");
        $pdo->exec("SET LOCAL DateStyle = 'ISO, YMD'");
        $pdo->exec('SET LOCAL extra_float_digits = 3');
        $tenant = $pdo->prepare('SELECT tenant_id::text FROM ' . cutoverQuoted($publicSchema) . '.tenants WHERE lower(slug) = lower(?)');
        $tenant->execute([$slug]);
        $ids = $tenant->fetchAll(PDO::FETCH_COLUMN);
        if (count($ids) !== 1 || !is_string($ids[0])) {
            throw new RuntimeException('PC1 has no one store named ' . $slug);
        }
        $tenantId = strtolower($ids[0]);
        $schema = cutoverSchemaName($pdo, $tenantId);
        $moment = $pdo->query('SELECT transaction_timestamp()::text, current_setting(\'server_version\')');
        $read = $moment === false ? [] : $moment->fetch(PDO::FETCH_NUM);
        if (!mkdir($directory . '/tables', 0700, true)) {
            throw new RuntimeException('could not make ' . $directory);
        }
        $manifest = [
            'pc1_slug' => $slug,
            'pc1_tenant_id' => $tenantId,
            'pc1_schema' => $schema,
            'read_at' => is_array($read) ? ($read[0] ?? null) : null,
            'pc1_server_version' => is_array($read) ? ($read[1] ?? null) : null,
            'tables' => [],
            'public_tables_not_copied' => [],
        ];
        // Which rows of each table are the store's, as a condition on the
        // table's alias. Every row of the store's own schema is the store's.
        $filters = [];
        foreach (cutoverTableNames($pdo, $schema) as $table) {
            $filters[$schema . '.' . $table] = ['schema' => $schema, 'table' => $table, 'where' => static fn (string $alias): string => 'TRUE', 'store_column' => null, 'pointed_to_by' => []];
        }
        $unscoped = [];
        foreach (cutoverTableNames($pdo, $publicSchema) as $table) {
            if (in_array('tenant_id', cutoverColumnNames($pdo, $publicSchema, $table), true)) {
                $store = $pdo->quote($tenantId);
                $filters[$publicSchema . '.' . $table] = ['schema' => $publicSchema, 'table' => $table, 'where' => static fn (string $alias): string => $alias . '.tenant_id::text = ' . $store, 'store_column' => 'tenant_id', 'pointed_to_by' => []];
            } else {
                $unscoped[] = $table;
            }
        }
        $filters += cutoverPointedTo($pdo, $schema, $publicSchema, $unscoped, $filters);
        foreach ($filters as $key => $filter) {
            $manifest['tables'][$key] = cutoverTable($pdo, $filter['schema'], $filter['table'], $directory, $filter['where']('copied'))
                + ['store_column' => $filter['store_column'], 'pointed_to_by' => $filter['pointed_to_by']];
        }
        foreach ($unscoped as $table) {
            if (!isset($filters[$publicSchema . '.' . $table])) {
                $manifest['public_tables_not_copied'][] = $table;
            }
        }
        $pdo->exec('COMMIT');
    } catch (Throwable $error) {
        $pdo->exec('ROLLBACK');
        throw $error;
    }
    cutoverWrite($directory . '/manifest.json', json_encode($manifest, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR) . "\n");

    return $manifest;
}

/**
 * The public tables, among $unscoped, that copied rows point to by foreign
 * key, each with the condition that picks only the rows pointed to. A table
 * is reached from tables already reached, round by round, so a condition only
 * ever names tables settled before it and a cycle of keys cannot loop.
 *
 * @param list<string> $unscoped
 * @param array<string, array{schema: string, table: string, where: callable(string): string, store_column: ?string, pointed_to_by: list<string>}> $settled
 * @return array<string, array{schema: string, table: string, where: callable(string): string, store_column: ?string, pointed_to_by: list<string>}>
 */
function cutoverPointedTo(PDO $pdo, string $schema, string $publicSchema, array $unscoped, array $settled): array
{
    $keys = $pdo->prepare(
        "SELECT src_ns.nspname AS source_schema, src.relname AS source_table, tgt.relname AS target_table, con.conname,
                (SELECT json_agg(json_build_array(sa.attname, ta.attname) ORDER BY k.n)
                 FROM unnest(con.conkey, con.confkey) WITH ORDINALITY AS k(source_number, target_number, n)
                 JOIN pg_catalog.pg_attribute AS sa ON sa.attrelid = con.conrelid AND sa.attnum = k.source_number
                 JOIN pg_catalog.pg_attribute AS ta ON ta.attrelid = con.confrelid AND ta.attnum = k.target_number)::text AS pairs
         FROM pg_catalog.pg_constraint AS con
         JOIN pg_catalog.pg_class AS src ON src.oid = con.conrelid
         JOIN pg_catalog.pg_namespace AS src_ns ON src_ns.oid = src.relnamespace
         JOIN pg_catalog.pg_class AS tgt ON tgt.oid = con.confrelid
         JOIN pg_catalog.pg_namespace AS tgt_ns ON tgt_ns.oid = tgt.relnamespace
         WHERE con.contype = 'f' AND tgt_ns.nspname = ? AND src_ns.nspname IN (?, ?)
         ORDER BY src_ns.nspname, src.relname, con.conname"
    );
    $keys->execute([$publicSchema, $schema, $publicSchema]);
    $edges = [];
    foreach ($keys->fetchAll(PDO::FETCH_ASSOC) as $row) {
        if (!is_array($row) || !is_string($row['pairs'] ?? null)) {
            throw new RuntimeException('PC1 gave a foreign key that could not be read');
        }
        $pairs = [];
        $decoded = json_decode($row['pairs'], true, 4, JSON_THROW_ON_ERROR);
        foreach (is_array($decoded) ? $decoded : [] as $pair) {
            if (!is_array($pair) || count($pair) !== 2) {
                throw new RuntimeException('PC1 gave a foreign key that could not be read');
            }
            $pairs[] = [cutoverIdentifier($pair[0]), cutoverIdentifier($pair[1])];
        }
        if ($pairs === []) {
            throw new RuntimeException('PC1 gave a foreign key with no columns');
        }
        $edges[] = [
            'source' => cutoverIdentifier($row['source_schema'] ?? null) . '.' . cutoverIdentifier($row['source_table'] ?? null),
            'target' => cutoverIdentifier($row['target_table'] ?? null),
            'name' => cutoverIdentifier($row['conname'] ?? null),
            'pairs' => $pairs,
        ];
    }
    $found = [];
    $depth = 0;
    do {
        $round = [];
        foreach ($unscoped as $table) {
            $key = $publicSchema . '.' . $table;
            if (isset($settled[$key]) || isset($found[$key])) {
                continue;
            }
            $ways = [];
            $names = [];
            foreach ($edges as $edge) {
                $from = $settled[$edge['source']] ?? $found[$edge['source']] ?? null;
                if ($edge['target'] !== $table || $from === null) {
                    continue;
                }
                $ways[] = ['from' => $from, 'pairs' => $edge['pairs']];
                $names[] = $edge['source'] . ' (' . $edge['name'] . ')';
            }
            if ($ways !== []) {
                $level = ++$depth;
                $round[$key] = [
                    'schema' => $publicSchema,
                    'table' => $table,
                    'where' => static function (string $alias) use ($ways, $level): string {
                        $any = [];
                        foreach ($ways as $number => $way) {
                            $inner = 'r' . $level . '_' . $number;
                            $match = [];
                            foreach ($way['pairs'] as $pair) {
                                $match[] = $inner . '.' . cutoverQuoted($pair[0]) . ' = ' . $alias . '.' . cutoverQuoted($pair[1]);
                            }
                            [$sourceSchema, $sourceTable] = [$way['from']['schema'], $way['from']['table']];
                            $any[] = 'EXISTS (SELECT 1 FROM ' . cutoverQuoted($sourceSchema) . '.' . cutoverQuoted($sourceTable) . ' AS ' . $inner
                                . ' WHERE (' . $way['from']['where']($inner) . ') AND ' . implode(' AND ', $match) . ')';
                        }

                        return '(' . implode(' OR ', $any) . ')';
                    },
                    'store_column' => null,
                    'pointed_to_by' => $names,
                ];
            }
        }
        $found += $round;
    } while ($round !== []);

    return $found;
}

/**
 * The store's schema, found in the catalog rather than assumed.
 */
function cutoverSchemaName(PDO $pdo, string $tenantId): string
{
    if (preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/', $tenantId) !== 1) {
        throw new RuntimeException('the PC1 store id is not a uuid');
    }
    $found = $pdo->prepare('SELECT nspname FROM pg_catalog.pg_namespace WHERE nspname IN (?, ?)');
    $found->execute(['tenant_' . str_replace('-', '_', $tenantId), 'tenant_' . str_replace('-', '', $tenantId)]);
    $names = $found->fetchAll(PDO::FETCH_COLUMN);
    if (count($names) !== 1 || !is_string($names[0])) {
        throw new RuntimeException('the PC1 store schema was not found exactly once');
    }

    return $names[0];
}

/**
 * @return list<string>
 */
function cutoverTableNames(PDO $pdo, string $schema): array
{
    $tables = $pdo->prepare(
        "SELECT c.relname FROM pg_catalog.pg_class AS c
         JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
         WHERE n.nspname = ? AND c.relkind IN ('r', 'p') AND NOT c.relispartition
         ORDER BY c.relname"
    );
    $tables->execute([$schema]);
    $names = [];
    foreach ($tables->fetchAll(PDO::FETCH_COLUMN) as $name) {
        $names[] = cutoverIdentifier($name);
    }

    return $names;
}

/**
 * @return list<string>
 */
function cutoverColumnNames(PDO $pdo, string $schema, string $table): array
{
    $columns = $pdo->prepare('SELECT column_name FROM information_schema.columns WHERE table_schema = ? AND table_name = ? ORDER BY ordinal_position');
    $columns->execute([$schema, $table]);
    $names = [];
    foreach ($columns->fetchAll(PDO::FETCH_COLUMN) as $name) {
        if (is_string($name)) {
            $names[] = $name;
        }
    }

    return $names;
}

/**
 * Copies one table's rows, whole, in key order, one JSON object per line.
 *
 * @return array<string, mixed>
 */
function cutoverTable(PDO $pdo, string $schema, string $table, string $directory, string $where): array
{
    $columns = $pdo->prepare(
        'SELECT column_name, data_type, udt_name, is_nullable, column_default
         FROM information_schema.columns WHERE table_schema = ? AND table_name = ? ORDER BY ordinal_position'
    );
    $columns->execute([$schema, $table]);
    $constraints = $pdo->prepare(
        "SELECT con.conname, con.contype::text AS kind, pg_catalog.pg_get_constraintdef(con.oid) AS definition
         FROM pg_catalog.pg_constraint AS con
         JOIN pg_catalog.pg_class AS c ON c.oid = con.conrelid
         JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
         WHERE n.nspname = ? AND c.relname = ? ORDER BY con.conname"
    );
    $constraints->execute([$schema, $table]);
    $name = cutoverQuoted($schema) . '.' . cutoverQuoted($table);
    $file = 'tables/' . $schema . '.' . $table . '.ndjson';
    $handle = fopen($directory . '/' . $file, 'xb');
    if ($handle === false) {
        throw new RuntimeException('could not write ' . $file);
    }
    chmod($directory . '/' . $file, 0600);
    $hash = hash_init('sha256');
    $rows = 0;
    try {
        $pdo->exec('DECLARE cutover_rows NO SCROLL CURSOR FOR SELECT row_to_json(copied)::text FROM ' . $name . ' AS copied'
            . ' WHERE ' . $where . ' ORDER BY ' . cutoverOrder($pdo, $schema, $table));
        do {
            $batch = $pdo->query('FETCH FORWARD 2000 FROM cutover_rows');
            $lines = $batch === false ? [] : $batch->fetchAll(PDO::FETCH_COLUMN);
            // One write per batch: a write per row is slow on a mounted
            // Windows folder, and the bytes written are the same.
            $text = '';
            foreach ($lines as $line) {
                if (!is_string($line)) {
                    throw new RuntimeException('PC1 gave a row that is not JSON in ' . $schema . '.' . $table);
                }
                $text .= $line . "\n";
                $rows++;
            }
            hash_update($hash, $text);
            if ($text !== '' && fwrite($handle, $text) !== strlen($text)) {
                throw new RuntimeException('could not write ' . $file);
            }
        } while ($lines !== []);
        $pdo->exec('CLOSE cutover_rows');
    } finally {
        fclose($handle);
    }

    return [
        'file' => $file,
        'rows' => $rows,
        'sha256' => hash_final($hash),
        'columns' => $columns->fetchAll(PDO::FETCH_ASSOC),
        'constraints' => $constraints->fetchAll(PDO::FETCH_ASSOC),
    ];
}

/**
 * The primary key's columns, so a copy is always in the same order; a table
 * with no primary key is ordered by every column.
 */
function cutoverOrder(PDO $pdo, string $schema, string $table): string
{
    $key = $pdo->prepare(
        "SELECT a.attname
         FROM pg_catalog.pg_index AS i
         JOIN pg_catalog.pg_class AS c ON c.oid = i.indrelid
         JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
         JOIN LATERAL unnest(i.indkey) WITH ORDINALITY AS k(attnum, position) ON true
         JOIN pg_catalog.pg_attribute AS a ON a.attrelid = c.oid AND a.attnum = k.attnum
         WHERE n.nspname = ? AND c.relname = ? AND i.indisprimary
         ORDER BY k.position"
    );
    $key->execute([$schema, $table]);
    $names = $key->fetchAll(PDO::FETCH_COLUMN);
    if ($names === []) {
        $names = cutoverColumnNames($pdo, $schema, $table);
    }
    if ($names === []) {
        return '1';
    }

    return implode(', ', array_map(static fn (mixed $name): string => cutoverQuoted(cutoverIdentifier($name)), $names));
}

function cutoverIdentifier(mixed $name): string
{
    if (!is_string($name) || preg_match('/^[a-z_][a-z0-9_$]{0,62}$/', $name) !== 1) {
        throw new RuntimeException('PC1 has a name this tool will not quote: ' . (is_string($name) ? $name : gettype($name)));
    }

    return $name;
}

function cutoverQuoted(string $name): string
{
    return '"' . cutoverIdentifier($name) . '"';
}

function cutoverWrite(string $path, string $text): void
{
    $handle = fopen($path, 'xb');
    if ($handle === false || fwrite($handle, $text) !== strlen($text)) {
        throw new RuntimeException('could not write ' . $path);
    }
    fclose($handle);
    chmod($path, 0600);
}

function cutoverEnv(string $name): string
{
    $value = getenv($name);
    if (!is_string($value) || $value === '') {
        throw new RuntimeException($name . ' is required in .env (the read-only PC1 login)');
    }

    return $value;
}

if (PHP_SAPI === 'cli' && isset($argv[0]) && realpath($argv[0]) === realpath(__FILE__)) {
    loadDotEnv(dirname(__DIR__) . '/.env');
    $slug = $argv[1] ?? '';
    if (preg_match('/^[a-z0-9][a-z0-9-]{0,62}$/', $slug) !== 1) {
        fwrite(STDERR, "usage: php bin/cutover-extract.php <pc1 store slug>\n");
        exit(1);
    }
    $directory = dirname(__DIR__) . '/var/cutover/' . $slug . '/snapshot-' . gmdate('Ymd\THis\Z');
    try {
        if (!is_dir(dirname($directory)) && !mkdir(dirname($directory), 0700, true)) {
            throw new RuntimeException('could not make ' . dirname($directory));
        }
        $pdo = new PDO(
            'pgsql:host=' . cutoverEnv('PC1_RO_HOST') . ';port=' . cutoverEnv('PC1_RO_PORT')
                . ';dbname=' . cutoverEnv('PC1_RO_DATABASE') . ';sslmode=require'
                . ";options='-c default_transaction_read_only=on'",
            cutoverEnv('PC1_RO_USER'),
            cutoverEnv('PC1_RO_PASSWORD'),
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
        );
        $manifest = cutoverExtract($pdo, $slug, $directory);
        $rows = 0;
        $tables = is_array($manifest['tables']) ? $manifest['tables'] : [];
        foreach ($tables as $table) {
            $rows += is_array($table) && is_int($table['rows'] ?? null) ? $table['rows'] : 0;
        }
        fwrite(STDOUT, 'copied ' . count($tables) . ' PC1 tables, ' . $rows . ' rows, to ' . $directory . "\n");
    } catch (Throwable $error) {
        // A PDO error can carry the connection details; say only what failed.
        fwrite(STDERR, ($error instanceof PDOException ? 'PC1 could not be read: ' . $error->getCode() : $error->getMessage()) . "\n");
        exit(1);
    }
}
