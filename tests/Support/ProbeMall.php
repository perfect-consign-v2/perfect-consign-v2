<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PDO;
use PerfectConsign\Schema\MigrationFileChanged;
use PerfectConsign\Schema\SchemaCatalog;
use PerfectConsign\Schema\SchemaMigrator;
use PerfectConsign\Schema\TenantBaselineMismatch;
use RuntimeException;

final class ProbeMall
{
    public const SLUG = 'webprobe';

    public const USERNAME = 'owner';

    public const PASSWORD = 'web-probe-owner';

    public const EMAIL = 'owner@webprobe.test';

    public const DISPLAY_NAME = 'Web Probe';

    public const PERIOD_START = '2020-01-01';

    public const PERIOD_END = '2035-12-31';

    public const POSTING_DATE = '2026-06-15';

    public const MONTH = '2026-06';

    public static function ensure(string $root): void
    {
        require_once $root . DIRECTORY_SEPARATOR . 'bin' . DIRECTORY_SEPARATOR . 'load-env.php';
        loadDotEnv($root . DIRECTORY_SEPARATOR . '.env');
        TestMailEnv::clear();
        self::fill('PC2_DB_HOST', '127.0.0.1');
        self::fill('PC2_DB_PORT', '5436');
        self::fill('PC2_DB_NAME', 'consign');
        self::fill('PC2_DB_USER', 'pc2');
        self::fill('PC2_DB_PASSWORD', 'pc2');
        self::requireDatabaseEnv();
        $attempts = 0;
        while (true) {
            try {
                self::bringCurrent($root);

                return;
            } catch (RuntimeException $error) {
                if (!str_contains($error->getMessage(), 'a migration is already running') || $attempts >= 50) {
                    throw $error;
                }
                $attempts++;
                usleep(100_000);
            }
        }
    }

    private static function bringCurrent(string $root): void
    {
        $migrator = new SchemaMigrator(self::admin(), new SchemaCatalog($root . DIRECTORY_SEPARATOR . 'sql'));
        $migrator->migratePlatform();
        // platform-after is empty on the two-installer baseline (roles are in 000).
        $migrator->migratePlatformAfter();
        if (!self::exists()) {
            self::run($root, 'bin' . DIRECTORY_SEPARATOR . 'provision-tenant.php', [self::SLUG, self::DISPLAY_NAME, 'America/Los_Angeles']);
        } else {
            self::current($root, $migrator);
            self::admin()->prepare('UPDATE platform.tenants SET display_name = ? WHERE slug = ?')->execute([
                self::DISPLAY_NAME,
                self::SLUG,
            ]);
        }
        self::bringTenants($migrator);
        self::withOwnerEnv(self::PASSWORD, self::EMAIL, static function () use ($root): void {
            self::run($root, 'bin' . DIRECTORY_SEPARATOR . 'set-owner.php', [self::SLUG, self::USERNAME]);
        });
        self::resetMallMoney();
        self::resetOwnerAccess();
    }

    /**
     * Lifecycle tests may suspend the probe owner. Restore sign-in before the next HTTP suite.
     */
    public static function resetOwnerAccess(): void
    {
        $pdo = self::admin();
        $statement = $pdo->prepare(
            'UPDATE platform.owners o
             SET can_sign_in = true
             FROM platform.tenants t
             WHERE t.id = o.tenant_id AND t.slug = ? AND o.username = ?'
        );
        $statement->execute([self::SLUG, self::USERNAME]);
    }

    /**
     * set-owner.php reads PC2_OWNER_* from the process env. Leave the caller's
     * values in place afterward so mall/demo resets do not inherit the probe email.
     */
    private static function withOwnerEnv(string $password, string $email, callable $run): void
    {
        $previousPassword = getenv('PC2_OWNER_PASSWORD');
        $previousEmail = getenv('PC2_OWNER_EMAIL');
        $previousPasswordEnv = $_ENV['PC2_OWNER_PASSWORD'] ?? null;
        $previousEmailEnv = $_ENV['PC2_OWNER_EMAIL'] ?? null;
        putenv('PC2_OWNER_PASSWORD=' . $password);
        $_ENV['PC2_OWNER_PASSWORD'] = $password;
        putenv('PC2_OWNER_EMAIL=' . $email);
        $_ENV['PC2_OWNER_EMAIL'] = $email;
        try {
            $run();
        } finally {
            self::restoreEnv('PC2_OWNER_PASSWORD', $previousPassword, $previousPasswordEnv);
            self::restoreEnv('PC2_OWNER_EMAIL', $previousEmail, $previousEmailEnv);
        }
    }

    private static function restoreEnv(string $name, string|false $getenvValue, mixed $envValue): void
    {
        if ($getenvValue !== false) {
            putenv($name . '=' . $getenvValue);
        } else {
            putenv($name);
        }
        if (is_string($envValue)) {
            $_ENV[$name] = $envValue;
        } else {
            unset($_ENV[$name]);
        }
    }

    /**
     * Plants a booth stay the way an import of past history would, with no
     * first rent taken. The desk itself can only assign through
     * assign_booth, which refuses a start before the current rent period;
     * tests about earlier months need their stays planted.
     */
    /** The probe store's business date, from business_date(). */
    public static function today(): string
    {
        $pdo = self::admin();
        $schemaStmt = $pdo->prepare('SELECT schema_name FROM platform.tenants WHERE slug = ?');
        $schemaStmt->execute([self::SLUG]);
        $schema = $schemaStmt->fetchColumn();
        if (!is_string($schema) || preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1) {
            throw new RuntimeException('the web probe is missing');
        }
        $query = $pdo->query('SELECT ' . $schema . '.business_date()::text');
        $today = $query === false ? false : $query->fetchColumn();
        if (!is_string($today)) {
            throw new RuntimeException('the web probe has no business date');
        }

        return $today;
    }

    public static function plantStay(string $boothId, string $vendorId, string $startsOn, string $endsOn = '', ?int $rentMinor = null): string
    {
        $pdo = self::admin();
        $schemaStmt = $pdo->prepare('SELECT schema_name FROM platform.tenants WHERE slug = ?');
        $schemaStmt->execute([self::SLUG]);
        $schema = $schemaStmt->fetchColumn();
        if (!is_string($schema) || preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1) {
            throw new RuntimeException('the web probe is missing');
        }
        $pdo->exec('SET search_path TO ' . $schema . ', pg_catalog, extensions');
        $pdo->beginTransaction();
        $stay = $pdo->prepare(
            'INSERT INTO booth_assignments (booth_id, vendor_id, starts_on, ends_on)
             VALUES (?::uuid, ?::uuid, ?::date, NULLIF(?, \'\')::date) RETURNING id::text'
        );
        $stay->execute([$boothId, $vendorId, $startsOn, $endsOn]);
        $id = $stay->fetchColumn();
        if (!is_string($id)) {
            throw new RuntimeException('the planted stay was not made');
        }
        $rent = $pdo->prepare(
            'INSERT INTO assignment_rent (assignment_id, amount_minor)
             SELECT ?::uuid, COALESCE(?::bigint, (SELECT amount_minor FROM booth_rent_rates WHERE booth_id = ?::uuid))'
        );
        $rent->execute([$id, $rentMinor, $boothId]);
        $pdo->commit();

        return $id;
    }

    /**
     * HTTP suites flip prepaid/late-fee switches. A hung test must not leave the rent page on the debtors book.
     */
    public static function resetMallMoney(): void
    {
        $pdo = self::admin();
        $schemaStmt = $pdo->prepare('SELECT schema_name FROM platform.tenants WHERE slug = ?');
        $schemaStmt->execute([self::SLUG]);
        $schema = $schemaStmt->fetchColumn();
        if (!is_string($schema) || $schema === '' || preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1) {
            return;
        }
        $pdo->exec('SET search_path TO ' . $schema . ', pg_catalog, extensions');
        $pdo->exec(
            'UPDATE mall
             SET rent_prepaid_from_prior_sales = false,
                 late_fees_enabled = false,
                 late_fee_grace_days = 0,
                 late_fee_first_minor = 0,
                 late_fee_next_minor = 0,
                 tax_bps = 0,
                 cash_round_minor = 0'
        );
    }

    private static function bringTenants(SchemaMigrator $migrator): void
    {
        $listed = self::admin()->query('SELECT slug FROM platform.tenants ORDER BY slug');
        if ($listed === false) {
            return;
        }
        while (($slug = $listed->fetchColumn()) !== false) {
            if (!is_string($slug) || $slug === '') {
                continue;
            }
            try {
                $migrator->migrateTenant($slug);
            } catch (MigrationFileChanged | TenantBaselineMismatch) {
                continue;
            } catch (RuntimeException $error) {
                if (str_contains($error->getMessage(), 'older schema')) {
                    continue;
                }
                throw $error;
            }
        }
    }

    public static function forgetSignIns(string $username): void
    {
        $statement = self::admin()->prepare(
            "DELETE FROM platform.sign_in_attempts
             WHERE account_key = 'store:' || (SELECT id::text FROM platform.tenants WHERE slug = ?) || ':' || ?"
        );
        $statement->execute([self::SLUG, $username]);
    }

    public static function forgetEmailSignIns(string $email): void
    {
        $statement = self::admin()->prepare(
            "DELETE FROM platform.sign_in_attempts WHERE account_key = 'email:' || ? OR email_tried = ?"
        );
        $statement->execute([strtolower(trim($email)), strtolower(trim($email))]);
    }

    private static function current(string $root, SchemaMigrator $migrator): void
    {
        try {
            $migrator->migrateTenant(self::SLUG);
        } catch (MigrationFileChanged | TenantBaselineMismatch) {
            self::replace($root);
        } catch (RuntimeException $error) {
            if (!str_contains($error->getMessage(), 'older schema')) {
                throw $error;
            }
            self::replace($root);
        }
    }

    private static function replace(string $root): void
    {
        require_once $root . DIRECTORY_SEPARATOR . 'bin' . DIRECTORY_SEPARATOR . 'wipe-tenant.php';
        $pdo = self::admin();
        self::clearUsedPasswordResets($pdo, self::SLUG);
        \wipeTenant($pdo, self::SLUG, self::SLUG);
        self::run($root, 'bin' . DIRECTORY_SEPARATOR . 'provision-tenant.php', [self::SLUG, self::DISPLAY_NAME, 'America/Los_Angeles']);
    }

    /**
     * Password-reset rows no longer block wipe. Local probe DBs run as superuser and may
     * still clear used rows for this slug before wipeTenant.
     */
    private static function clearUsedPasswordResets(PDO $pdo, string $slug): void
    {
        $super = $pdo->query(
            "SELECT rolsuper FROM pg_roles WHERE rolname = current_user"
        );
        if ($super === false || $super->fetchColumn() !== true) {
            return;
        }
        $tenant = $pdo->prepare('SELECT id::text FROM platform.tenants WHERE slug = ?');
        $tenant->execute([$slug]);
        $tenantId = $tenant->fetchColumn();
        if (!is_string($tenantId) || $tenantId === '') {
            return;
        }
        $pdo->exec('SET event_triggers TO off');
        try {
            $pdo->exec('ALTER TABLE platform.password_resets DISABLE TRIGGER password_resets_append_only');
            $pdo->exec('ALTER TABLE platform.password_resets DISABLE TRIGGER password_resets_no_truncate');
            $pdo->prepare('DELETE FROM platform.password_resets WHERE tenant_id = ?::uuid')->execute([$tenantId]);
            $pdo->exec('ALTER TABLE platform.password_resets ENABLE ALWAYS TRIGGER password_resets_append_only');
            $pdo->exec('ALTER TABLE platform.password_resets ENABLE ALWAYS TRIGGER password_resets_no_truncate');
        } finally {
            $pdo->exec('SET event_triggers TO on');
        }
    }

    private static function fill(string $name, string $value): void
    {
        $current = getenv($name);
        if (is_string($current) && $current !== '') {
            return;
        }
        putenv($name . '=' . $value);
    }

    private static function requireDatabaseEnv(): void
    {
        foreach (['PC2_DB_HOST', 'PC2_DB_PORT', 'PC2_DB_NAME', 'PC2_DB_USER', 'PC2_DB_PASSWORD', 'PC2_APP_PASSWORD'] as $name) {
            $value = getenv($name);
            if (!is_string($value) || $value === '') {
                throw new RuntimeException($name . ' is required to run the web probe');
            }
        }
    }

    /**
     * Sets or clears the rule that sends the probe store's mail only to its
     * owner, as the installer does for a store moving from PC1, and empties
     * its held mail. Only the installer's own login can do this.
     */
    public static function mailOwnerOnly(bool $on): void
    {
        $pdo = self::admin();
        $pdo->prepare('DELETE FROM platform.mail_held WHERE tenant = ?')->execute([self::SLUG]);
        $pdo->prepare('DELETE FROM platform.mail_owner_only WHERE slug = ?')->execute([self::SLUG]);
        if ($on) {
            $pdo->prepare('INSERT INTO platform.mail_owner_only (slug, purpose) VALUES (?, ?)')->execute([self::SLUG, 'web test of owner-only mail']);
        }
    }

    /**
     * Keeps one stopped mail on the probe store's held list, as the mail
     * check does (sql/prove_mail_owner_only.sql proves the check itself).
     */
    public static function holdMail(string $address, string $subject): void
    {
        self::admin()->prepare('INSERT INTO platform.mail_held (tenant, address, subject) VALUES (?, ?, ?)')
            ->execute([self::SLUG, $address, $subject]);
    }

    private static function exists(): bool
    {
        $statement = self::admin()->prepare('SELECT 1 FROM platform.tenants WHERE slug = ?');
        $statement->execute([self::SLUG]);

        return $statement->fetchColumn() !== false;
    }

    private static function admin(): PDO
    {
        return new PDO(
            'pgsql:host=' . self::env('PC2_DB_HOST') . ';port=' . self::env('PC2_DB_PORT') . ';dbname=' . self::env('PC2_DB_NAME'),
            self::env('PC2_DB_USER'),
            self::env('PC2_DB_PASSWORD'),
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
        );
    }

    private static function env(string $name): string
    {
        $value = getenv($name);
        if (!is_string($value) || $value === '') {
            throw new RuntimeException($name . ' is required to run the web probe');
        }

        return $value;
    }

    /**
     * @param list<string> $arguments
     */
    private static function run(string $root, string $script, array $arguments): void
    {
        $command = array_merge([PHP_BINARY, $root . DIRECTORY_SEPARATOR . $script], $arguments);
        $pipes = [];
        $process = proc_open($command, [
            1 => ['pipe', 'w'],
            2 => ['pipe', 'w'],
        ], $pipes, $root, null, ['bypass_shell' => true]);
        if (!is_resource($process)) {
            throw new RuntimeException('could not run ' . $script);
        }
        $stdout = stream_get_contents($pipes[1]);
        $stderr = stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);
        $exit = proc_close($process);
        if ($exit !== 0) {
            $detail = trim(($stderr === false ? '' : $stderr) . ' ' . ($stdout === false ? '' : $stdout));
            throw new RuntimeException($script . ' failed: ' . $detail);
        }
    }
}
