<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use RuntimeException;

/**
 * A small copy of a PC1 store, written to a temporary folder the way
 * bin/cutover-extract.php writes one (a manifest with each file's row count
 * and SHA-256, one NDJSON file per table), so the cutover loader can be run
 * against a store whose every row the test chose. Tables the test does not
 * fill are written empty, as an extract writes a table with no rows.
 */
final class CutoverCopy
{
    public const SCHEMA = 'tenant_7e570000_0000_4000_8000_000000000001';

    /** Every PC1 table the loader reads from the store's own schema. */
    private const STORE_TABLES = [
        'booth_rent_late_fees', 'booth_rent_receipt_allocations', 'booth_rent_receipt_tenders', 'booth_rent_receipts',
        'booths', 'brands', 'categories', 'colors', 'consignor_booth_assignments', 'consignor_ledger_entries',
        'consignors', 'departments', 'gift_certificates', 'items', 'organizations', 'parties', 'party_roles',
        'payments', 'payout_items', 'payout_runs', 'payouts', 'persons', 'register_sessions', 'registers',
        'rent_deductions', 'sale_items', 'sale_returns', 'sale_return_lines', 'sales',
    ];

    /** Every public PC1 table the loader reads. */
    private const PUBLIC_TABLES = ['activity_log', 'tenant_users', 'tenants', 'users'];

    /** @var array<string, list<array<string, mixed>>> "schema.table" => rows */
    private array $tables = [];

    public function __construct()
    {
        foreach (self::STORE_TABLES as $table) {
            $this->tables[self::SCHEMA . '.' . $table] = [];
        }
        foreach (self::PUBLIC_TABLES as $table) {
            $this->tables['public.' . $table] = [];
        }
    }

    /**
     * Sets the rows of one of the store's own tables.
     *
     * @param list<array<string, mixed>> $rows
     */
    public function store(string $table, array $rows): self
    {
        $this->tables[self::SCHEMA . '.' . $table] = $rows;

        return $this;
    }

    /**
     * Sets the rows of one public table.
     *
     * @param list<array<string, mixed>> $rows
     */
    public function public(string $table, array $rows): self
    {
        $this->tables['public.' . $table] = $rows;

        return $this;
    }

    /**
     * Writes the copy under $parent/snapshot-<stamp>/ and returns that folder.
     */
    public function write(string $parent, string $stamp = '20261204T000000Z'): string
    {
        $directory = $parent . '/snapshot-' . $stamp;
        if (!is_dir($directory . '/tables') && !mkdir($directory . '/tables', 0700, true)) {
            throw new RuntimeException('could not make ' . $directory);
        }
        $manifest = [];
        foreach ($this->tables as $key => $rows) {
            $file = 'tables/' . $key . '.ndjson';
            $text = '';
            foreach ($rows as $row) {
                $text .= json_encode($row, JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES | JSON_PRESERVE_ZERO_FRACTION) . "\n";
            }
            if (file_put_contents($directory . '/' . $file, $text) === false) {
                throw new RuntimeException('could not write ' . $file);
            }
            $manifest[$key] = ['file' => $file, 'rows' => count($rows), 'sha256' => hash('sha256', $text), 'store_column' => null];
        }
        $written = json_encode([
            'pc1_slug' => 'test-store',
            'pc1_schema' => self::SCHEMA,
            'read_at' => '2026-12-04 00:00:00+00',
            'tables' => $manifest,
        ], JSON_THROW_ON_ERROR | JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES);
        if (file_put_contents($directory . '/manifest.json', $written) === false) {
            throw new RuntimeException('could not write the manifest');
        }

        return $directory;
    }

    /**
     * Removes a folder a test wrote (files, then folders, deepest first).
     */
    public static function remove(string $directory): void
    {
        if (!is_dir($directory)) {
            return;
        }
        $entries = scandir($directory);
        foreach ($entries === false ? [] : $entries as $entry) {
            if ($entry === '.' || $entry === '..') {
                continue;
            }
            $path = $directory . '/' . $entry;
            if (is_dir($path) && !is_link($path)) {
                self::remove($path);
            } else {
                unlink($path);
            }
        }
        rmdir($directory);
    }

    /**
     * Loads the loader's classes (they live in bin/, outside the autoloader).
     */
    public static function loadLoader(): void
    {
        $bin = dirname(__DIR__, 2) . '/bin/';
        require_once $bin . 'provision-tenant.php';
        foreach (['CutoverSnapshot', 'CutoverPlan', 'CutoverRow', 'CutoverRefusal', 'CutoverDays', 'CutoverDesk', 'CutoverKeys', 'CutoverReport', 'CutoverItems', 'CutoverBalances', 'CutoverBuild', 'CutoverReplay'] as $part) {
            require_once $bin . $part . '.php';
        }
    }
}
