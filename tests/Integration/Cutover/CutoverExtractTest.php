<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Integration\Cutover;

use PDO;
use PHPUnit\Framework\TestCase;

/**
 * The PC1 copy, against a small store shaped like PC1 (a public schema with
 * tenants and a shared table, and the store's own tenant_<id> schema): every
 * row of the store's own tables comes across whole, the store's public rows
 * come across and another store's do not, shared rows come across only when a
 * copied row points to them (two steps away too, and a key that points back
 * at its own table does not loop), the manifest's counts and checksums match
 * the files, and PC1 is only read.
 */
final class CutoverExtractTest extends TestCase
{
    private const STORE = '11111111-2222-4333-8444-555555555555';
    private const OTHER = '99999999-8888-4777-8666-555555555555';
    private const PUBLIC = 'pc1fake_public';
    private const SCHEMA = 'tenant_11111111_2222_4333_8444_555555555555';

    private PDO $pdo;

    private string $directory;

    public static function setUpBeforeClass(): void
    {
        require_once dirname(__DIR__, 3) . '/bin/cutover-extract.php';
    }

    protected function setUp(): void
    {
        $this->pdo = new PDO(
            'pgsql:host=' . $this->env('PC2_DB_HOST') . ';port=' . $this->env('PC2_DB_PORT') . ';dbname=' . $this->env('PC2_DB_NAME'),
            $this->env('PC2_DB_USER'),
            $this->env('PC2_DB_PASSWORD'),
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
        );
        $this->dropFake();
        $this->pdo->exec('CREATE SCHEMA ' . self::PUBLIC);
        $this->pdo->exec('CREATE SCHEMA ' . self::SCHEMA);
        $this->pdo->exec('CREATE TABLE ' . self::PUBLIC . '.tenants (tenant_id uuid PRIMARY KEY, slug text NOT NULL, settings jsonb NOT NULL)');
        $this->pdo->exec('CREATE TABLE ' . self::PUBLIC . '.users (id bigint PRIMARY KEY, tenant_id uuid NOT NULL, email text NOT NULL, password_hash text NOT NULL)');
        $this->pdo->exec('CREATE TABLE ' . self::PUBLIC . '.feature_flags (name text PRIMARY KEY)');
        $this->pdo->exec('CREATE TABLE ' . self::PUBLIC . '.titles (title_id bigint PRIMARY KEY, title text NOT NULL)');
        $this->pdo->exec('CREATE TABLE ' . self::PUBLIC . '.roles (role_id bigint PRIMARY KEY, role_name text NOT NULL)');
        $this->pdo->exec('CREATE TABLE ' . self::PUBLIC . '.people (person_id bigint PRIMARY KEY, email text NOT NULL, title_id bigint REFERENCES ' . self::PUBLIC . '.titles, manager_id bigint REFERENCES ' . self::PUBLIC . '.people)');
        $this->pdo->exec('CREATE TABLE ' . self::PUBLIC . '.memberships (tenant_id uuid NOT NULL, person_id bigint NOT NULL REFERENCES ' . self::PUBLIC . '.people, role_id bigint NOT NULL REFERENCES ' . self::PUBLIC . '.roles, PRIMARY KEY (tenant_id, person_id))');
        $this->pdo->exec('CREATE TABLE ' . self::SCHEMA . '.consignors (id bigint PRIMARY KEY, name text, phone text, balance_cents bigint, opened_at timestamptz, notes jsonb)');
        $this->pdo->exec('CREATE TABLE ' . self::SCHEMA . '.sale_items (sale_id bigint, line integer, price_cents bigint)');
        $this->pdo->exec('CREATE TABLE ' . self::SCHEMA . '.notes (note_id bigint PRIMARY KEY, written_by bigint REFERENCES ' . self::PUBLIC . '.people)');
        $this->pdo->exec("INSERT INTO " . self::PUBLIC . ".tenants VALUES ('" . self::STORE . "', 'beccas-bargains', '{\"tax_rate\": \"8.75\", \"mail\": {\"from\": \"becca@example.test\"}}'), ('" . self::OTHER . "', 'other-store', '{}')");
        $this->pdo->exec("INSERT INTO " . self::PUBLIC . ".users VALUES (1, '" . self::STORE . "', 'becca@example.test', '\$2y\$10\$hash'), (2, '" . self::OTHER . "', 'other@example.test', 'x')");
        $this->pdo->exec("INSERT INTO " . self::PUBLIC . ".feature_flags VALUES ('anything')");
        $this->pdo->exec("INSERT INTO " . self::PUBLIC . ".titles VALUES (1, 'Ms'), (2, 'Mr')");
        $this->pdo->exec("INSERT INTO " . self::PUBLIC . ".roles VALUES (1, 'owner'), (2, 'clerk'), (3, 'unused')");
        $this->pdo->exec("INSERT INTO " . self::PUBLIC . ".people VALUES (1, 'becca@example.test', 1, NULL), (2, 'other@example.test', 2, NULL), (3, 'writer@example.test', NULL, 1), (4, 'nobody@example.test', NULL, NULL)");
        $this->pdo->exec("INSERT INTO " . self::PUBLIC . ".memberships VALUES ('" . self::STORE . "', 1, 1), ('" . self::OTHER . "', 2, 2)");
        $this->pdo->exec('INSERT INTO ' . self::SCHEMA . '.notes VALUES (1, 3)');
        $this->pdo->exec("INSERT INTO " . self::SCHEMA . ".consignors VALUES (2, 'Bea O''Neil', NULL, -125, '2026-11-01 09:30:00+00', '{\"a\": [1, 2]}'), (1, 'Ada', '555-0100', 4200, NULL, NULL)");
        $this->pdo->exec('INSERT INTO ' . self::SCHEMA . '.sale_items SELECT 7, n, n * 100 FROM generate_series(1, 4500) AS n');
        $this->directory = sys_get_temp_dir() . '/cutover-extract-' . bin2hex(random_bytes(4));
    }

    protected function tearDown(): void
    {
        $this->dropFake();
        if (is_dir($this->directory)) {
            foreach (glob($this->directory . '/tables/*') ?: [] as $file) {
                unlink($file);
            }
            if (is_file($this->directory . '/manifest.json')) {
                unlink($this->directory . '/manifest.json');
            }
            rmdir($this->directory . '/tables');
            rmdir($this->directory);
        }
    }

    public function testEveryRowOfTheStoreComesAcrossWhole(): void
    {
        $manifest = cutoverExtract($this->pdo, 'Beccas-Bargains', $this->directory, self::PUBLIC);

        self::assertSame(self::STORE, $manifest['pc1_tenant_id']);
        self::assertSame(self::SCHEMA, $manifest['pc1_schema']);
        self::assertSame(['feature_flags'], $manifest['public_tables_not_copied']);
        $tables = $manifest['tables'];
        self::assertIsArray($tables);
        self::assertSame(
            [
                self::SCHEMA . '.consignors', self::SCHEMA . '.notes', self::SCHEMA . '.sale_items',
                self::PUBLIC . '.memberships', self::PUBLIC . '.tenants', self::PUBLIC . '.users',
                self::PUBLIC . '.people', self::PUBLIC . '.roles', self::PUBLIC . '.titles',
            ],
            array_keys($tables),
        );

        // The store's own rows, every column, exactly as stored, in key order.
        self::assertSame([
            ['id' => 1, 'name' => 'Ada', 'phone' => '555-0100', 'balance_cents' => 4200, 'opened_at' => null, 'notes' => null],
            ['id' => 2, 'name' => "Bea O'Neil", 'phone' => null, 'balance_cents' => -125, 'opened_at' => '2026-11-01T09:30:00+00:00', 'notes' => ['a' => [1, 2]]],
        ], $this->rows($tables[self::SCHEMA . '.consignors']));
        // A table with no key, larger than one fetch, comes across in full.
        $lines = $this->rows($tables[self::SCHEMA . '.sale_items']);
        self::assertCount(4500, $lines);
        self::assertSame(['sale_id' => 7, 'line' => 4500, 'price_cents' => 450000], $lines[4499]);
        // The store's public rows, whole; another store's, never.
        self::assertSame(
            [['tenant_id' => self::STORE, 'slug' => 'beccas-bargains', 'settings' => ['mail' => ['from' => 'becca@example.test'], 'tax_rate' => '8.75']]],
            $this->rows($tables[self::PUBLIC . '.tenants']),
        );
        self::assertSame(
            [['id' => 1, 'tenant_id' => self::STORE, 'email' => 'becca@example.test', 'password_hash' => '$2y$10$hash']],
            $this->rows($tables[self::PUBLIC . '.users']),
        );
        // Shared rows only when a copied row points to them: the store's staff
        // member and the note writer, their roles and titles; never another
        // store's person, a role or title no one here uses, or a stranger.
        self::assertSame(
            [['person_id' => 1, 'email' => 'becca@example.test', 'title_id' => 1, 'manager_id' => null], ['person_id' => 3, 'email' => 'writer@example.test', 'title_id' => null, 'manager_id' => 1]],
            $this->rows($tables[self::PUBLIC . '.people']),
        );
        self::assertSame([['role_id' => 1, 'role_name' => 'owner']], $this->rows($tables[self::PUBLIC . '.roles']));
        self::assertSame([['title_id' => 1, 'title' => 'Ms']], $this->rows($tables[self::PUBLIC . '.titles']));
        self::assertIsArray($tables[self::PUBLIC . '.people']);
        self::assertSame(
            [self::PUBLIC . '.memberships (memberships_person_id_fkey)', self::SCHEMA . '.notes (notes_written_by_fkey)'],
            $tables[self::PUBLIC . '.people']['pointed_to_by'],
        );
        self::assertIsArray($tables[self::PUBLIC . '.users']);
        self::assertSame('tenant_id', $tables[self::PUBLIC . '.users']['store_column']);
        self::assertFileExists($this->directory . '/manifest.json');
        self::assertFalse($this->pdo->inTransaction());
    }

    public function testAStoreThatIsNotThereStopsTheCopyAndWritesNothing(): void
    {
        try {
            cutoverExtract($this->pdo, 'no-such-store', $this->directory, self::PUBLIC);
            self::fail('a missing store was copied');
        } catch (\RuntimeException $error) {
            self::assertSame('PC1 has no one store named no-such-store', $error->getMessage());
        }
        self::assertDirectoryDoesNotExist($this->directory);
    }

    /**
     * @return list<mixed>
     */
    private function rows(mixed $table): array
    {
        self::assertIsArray($table);
        self::assertIsString($table['file']);
        $text = (string) file_get_contents($this->directory . '/' . $table['file']);
        self::assertSame($table['sha256'], hash('sha256', $text));
        $rows = [];
        foreach (explode("\n", rtrim($text, "\n")) as $line) {
            if ($line !== '') {
                $rows[] = json_decode($line, true, 512, JSON_THROW_ON_ERROR);
            }
        }
        self::assertIsInt($table['rows']);
        self::assertCount($table['rows'], $rows);

        return $rows;
    }

    private function dropFake(): void
    {
        $this->pdo->exec('DROP SCHEMA IF EXISTS ' . self::PUBLIC . ' CASCADE');
        $this->pdo->exec('DROP SCHEMA IF EXISTS ' . self::SCHEMA . ' CASCADE');
    }

    private function env(string $name): string
    {
        $value = getenv($name);
        if (!is_string($value) || $value === '') {
            self::fail($name . ' is required');
        }

        return $value;
    }
}
