<?php

declare(strict_types=1);

/**
 * Records the shape of one PC1 store, read-only, so the cutover extract can be
 * written against PC1's real tables (docs/business-rules.md, Moving a store
 * from PC1; plan claude/plan-2026-12-03-becca-cutover.md, P1).
 *
 *   php bin/cutover-pc1-schema.php beccas-bargains
 *
 * It reads PC1 through the read-only login in .env (PC1_RO_HOST, PC1_RO_PORT,
 * PC1_RO_DATABASE, PC1_RO_USER, PC1_RO_PASSWORD), inside one REPEATABLE READ
 * READ ONLY transaction with default_transaction_read_only on. It writes no row
 * of any customer, vendor or sale: only each table's columns, keys, checks and
 * row count, and the names of the store's setting keys, to
 * var/cutover/<pc1 slug>/pc1-schema.json. The password is never printed.
 */

require_once __DIR__ . '/load-env.php';

/**
 * @return array<string, mixed>
 */
function cutoverPc1Schema(PDO $pdo, string $slug): array
{
    $pdo->exec('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
    try {
        $tenant = $pdo->prepare('SELECT tenant_id::text AS tenant_id, settings::text AS settings FROM public.tenants WHERE lower(slug) = lower(?)');
        $tenant->execute([$slug]);
        $rows = $tenant->fetchAll(PDO::FETCH_ASSOC);
        if (count($rows) !== 1 || !is_array($rows[0]) || !is_string($rows[0]['tenant_id'] ?? null)) {
            throw new RuntimeException('PC1 has no one store named ' . $slug);
        }
        $tenantId = strtolower($rows[0]['tenant_id']);
        $schema = cutoverPc1SchemaName($pdo, $tenantId);
        $settings = json_decode(is_string($rows[0]['settings'] ?? null) ? $rows[0]['settings'] : 'null', true);
        $shape = [
            'pc1_slug' => $slug,
            'pc1_tenant_id' => $tenantId,
            'pc1_schema' => $schema,
            'read_at' => gmdate('c'),
            'setting_keys' => is_array($settings) ? cutoverPc1Keys($settings, '') : [],
            'tables' => cutoverPc1Tables($pdo, $schema),
            'public_tables' => cutoverPc1Tables($pdo, 'public'),
        ];
        $pdo->exec('COMMIT');

        return $shape;
    } catch (Throwable $error) {
        $pdo->exec('ROLLBACK');
        throw $error;
    }
}

/**
 * The store's schema, found in the catalog rather than assumed.
 */
function cutoverPc1SchemaName(PDO $pdo, string $tenantId): string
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
 * Setting names only, never their values.
 *
 * @param array<mixed> $settings
 * @return list<string>
 */
function cutoverPc1Keys(array $settings, string $prefix): array
{
    $keys = [];
    foreach ($settings as $key => $value) {
        $name = $prefix . (string) $key;
        $keys[] = $name;
        if (is_array($value) && !array_is_list($value)) {
            array_push($keys, ...cutoverPc1Keys($value, $name . '.'));
        }
    }

    return $keys;
}

/**
 * @return array<string, array{rows: int, columns: list<array<string, mixed>>, constraints: list<array<string, string>>}>
 */
function cutoverPc1Tables(PDO $pdo, string $schema): array
{
    $tables = $pdo->prepare(
        "SELECT c.relname FROM pg_catalog.pg_class AS c
         JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
         WHERE n.nspname = ? AND c.relkind IN ('r', 'p')
         ORDER BY c.relname"
    );
    $tables->execute([$schema]);
    $columns = $pdo->prepare(
        'SELECT column_name, data_type, udt_name, is_nullable, column_default
         FROM information_schema.columns
         WHERE table_schema = ? AND table_name = ?
         ORDER BY ordinal_position'
    );
    $constraints = $pdo->prepare(
        "SELECT con.conname, con.contype::text AS kind, pg_catalog.pg_get_constraintdef(con.oid) AS definition
         FROM pg_catalog.pg_constraint AS con
         JOIN pg_catalog.pg_class AS c ON c.oid = con.conrelid
         JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
         WHERE n.nspname = ? AND c.relname = ?
         ORDER BY con.conname"
    );
    $shape = [];
    foreach ($tables->fetchAll(PDO::FETCH_COLUMN) as $table) {
        if (!is_string($table) || preg_match('/^[a-z_][a-z0-9_]{0,62}$/', $table) !== 1) {
            throw new RuntimeException('PC1 has a table name this tool will not quote');
        }
        $columns->execute([$schema, $table]);
        $constraints->execute([$schema, $table]);
        $count = $pdo->query('SELECT count(*) FROM ' . $schema . '.' . $table);
        $shape[$table] = [
            'rows' => $count === false ? -1 : (int) $count->fetchColumn(),
            'columns' => $columns->fetchAll(PDO::FETCH_ASSOC),
            'constraints' => $constraints->fetchAll(PDO::FETCH_ASSOC),
        ];
    }

    return $shape;
}

function cutoverPc1Env(string $name): string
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
    if (!is_string($slug) || preg_match('/^[a-z0-9][a-z0-9-]{0,62}$/', $slug) !== 1) {
        fwrite(STDERR, "usage: php bin/cutover-pc1-schema.php <pc1 store slug>\n");
        exit(1);
    }
    try {
        $pdo = new PDO(
            'pgsql:host=' . cutoverPc1Env('PC1_RO_HOST') . ';port=' . cutoverPc1Env('PC1_RO_PORT')
                . ';dbname=' . cutoverPc1Env('PC1_RO_DATABASE') . ';sslmode=require'
                . ";options='-c default_transaction_read_only=on'",
            cutoverPc1Env('PC1_RO_USER'),
            cutoverPc1Env('PC1_RO_PASSWORD'),
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
        );
        $shape = cutoverPc1Schema($pdo, $slug);
        $directory = dirname(__DIR__) . '/var/cutover/' . $slug;
        if (!is_dir($directory) && !mkdir($directory, 0700, true)) {
            throw new RuntimeException('could not make ' . $directory);
        }
        $path = $directory . '/pc1-schema.json';
        if (file_put_contents($path, json_encode($shape, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR) . "\n") === false) {
            throw new RuntimeException('could not write ' . $path);
        }
        $tables = $shape['tables'];
        fwrite(STDOUT, 'wrote ' . (is_array($tables) ? count($tables) : 0) . ' PC1 tables to ' . $path . "\n");
    } catch (Throwable $error) {
        // A PDO error can carry the DSN; say only what failed.
        fwrite(STDERR, ($error instanceof PDOException ? 'PC1 could not be read: ' . $error->getCode() : $error->getMessage()) . "\n");
        exit(1);
    }
}
