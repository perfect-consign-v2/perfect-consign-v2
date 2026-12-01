<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Integration\Password;

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Feature\Password\CurrentPasswordCheck;
use PerfectConsign\Feature\Password\EmailChanges;
use PerfectConsign\Feature\Password\OwnPassword;
use PerfectConsign\Feature\Password\PasswordChoice;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Tenant\TenantRecord;
use PerfectConsign\Tests\Support\EmailChangeKit;
use PerfectConsign\Tests\Support\ProbeMall;
use PerfectConsign\Tests\Support\SignInTestKit;
use PDO;
use PHPUnit\Framework\TestCase;

/**
 * An email change against the real database, as the web role: the open link
 * names only its own account, a newer request ends the older link, and
 * confirming spends the link and writes the address.
 */
final class EmailChangeFlowTest extends TestCase
{
    private const ORIGIN = 'http://127.0.0.1:8097';

    public function testALinkOpensOnlyForItsAccountAndIsSpentOnceConfirmed(): void
    {
        ProbeMall::ensure(dirname(__DIR__, 3));
        $admin = $this->connect($this->env('STALL_DB_USER'), $this->env('STALL_DB_PASSWORD'));
        $app = $this->connect('stall_app', $this->env('STALL_APP_PASSWORD'));
        $tenant = $this->tenant($admin);
        $ownerId = $this->ownerId($admin, $tenant);
        $next = 'move-' . bin2hex(random_bytes(4)) . '@example.test';
        $mail = tempnam(sys_get_temp_dir(), 'pc-mail-');
        if ($mail === false) {
            self::fail('the mail file could not be created');
        }
        $previous = getenv('STALL_MAIL_FILE');
        putenv('STALL_MAIL_FILE=' . $mail);
        $roles = new DatabaseRole($app);
        $passwords = new OwnPassword($app, $roles, new PasswordChoice(), new CurrentPasswordCheck(SignInTestKit::gate($app)));
        $request = EmailChangeKit::request($app, $roles, new Statements($app), $passwords);
        $changes = new EmailChanges($app);
        $account = ['kind' => 'owner', 'id' => $ownerId, 'username' => ProbeMall::USERNAME, 'email' => ProbeMall::EMAIL];
        try {
            $app->exec('SET search_path TO ' . $tenant->schema . ', pg_catalog, extensions');
            $roles->assume($tenant->role);
            self::assertSame($next, $request->ask($tenant, $account, ProbeMall::PASSWORD, $next, self::ORIGIN));
            $first = $this->token($this->text($mail));
            self::assertSame($next, $request->pending($tenant, 'owner', $ownerId, $first));
            $roles->reset();
            self::assertSame($next, $changes->pending($tenant, 'owner', $ownerId, $first));
            self::assertNull($changes->pending($tenant, 'staff', $ownerId, $first));
            self::assertNull($changes->pending($tenant, 'owner', '01900000-0000-7000-8000-0000000000e9', $first));
            self::assertNull($changes->pending($tenant, 'owner', $ownerId, 'short'));
            self::assertSame(ProbeMall::EMAIL, $this->ownerEmail($admin, $ownerId));

            $roles->assume($tenant->role);
            file_put_contents($mail, '');
            $request->ask($tenant, $account, ProbeMall::PASSWORD, $next, self::ORIGIN);
            $second = $this->token($this->text($mail));
            self::assertNull($request->pending($tenant, 'owner', $ownerId, $first));
            self::assertSame($next, $request->pending($tenant, 'owner', $ownerId, $second));

            $app->beginTransaction();
            self::assertSame($next, $request->confirm($tenant, 'owner', $ownerId, $second));
            $app->commit();
            self::assertNull($request->pending($tenant, 'owner', $ownerId, $second));
            self::assertSame($next, $this->ownerEmail($admin, $ownerId));
            try {
                $request->confirm($tenant, 'owner', $ownerId, $second);
                self::fail('a spent email-change link was accepted');
            } catch (\InvalidArgumentException $error) {
                self::assertSame(EmailChanges::EXPIRED, $error->getMessage());
            }
        } finally {
            if ($app->inTransaction()) {
                $app->rollBack();
            }
            $restore = $admin->prepare('UPDATE platform.owners SET email = ? WHERE id = ?::uuid');
            $restore->execute([ProbeMall::EMAIL, $ownerId]);
            if (is_string($previous) && $previous !== '') {
                putenv('STALL_MAIL_FILE=' . $previous);
            } else {
                putenv('STALL_MAIL_FILE');
            }
            if (is_file($mail)) {
                unlink($mail);
            }
        }
    }

    private function token(string $mail): string
    {
        $found = preg_match('#/email-change/([A-Za-z0-9_-]{43})#', $mail, $matched);
        if ($found !== 1 || !isset($matched[1])) {
            self::fail('the email-change link was not mailed');
        }

        return $matched[1];
    }

    private function text(string $path): string
    {
        $text = file_get_contents($path);

        return is_string($text) ? $text : '';
    }

    private function ownerId(PDO $pdo, TenantRecord $tenant): string
    {
        $statement = $pdo->prepare('SELECT id::text FROM platform.owners WHERE tenant_id = ?::uuid AND username = ?');
        $statement->execute([$tenant->id, ProbeMall::USERNAME]);
        $id = $statement->fetchColumn();
        if (!is_string($id)) {
            self::fail('the webprobe owner is missing');
        }

        return $id;
    }

    private function ownerEmail(PDO $pdo, string $ownerId): string
    {
        $statement = $pdo->prepare('SELECT email FROM platform.owners WHERE id = ?::uuid');
        $statement->execute([$ownerId]);
        $email = $statement->fetchColumn();
        if (!is_string($email)) {
            self::fail('the webprobe owner email is missing');
        }

        return $email;
    }

    private function tenant(PDO $pdo): TenantRecord
    {
        $statement = $pdo->prepare(
            'SELECT id::text AS id, slug, schema_name, display_name FROM platform.tenants WHERE slug = ?'
        );
        $statement->execute([ProbeMall::SLUG]);
        $row = $statement->fetch();
        $id = is_array($row) ? ($row['id'] ?? null) : null;
        $slug = is_array($row) ? ($row['slug'] ?? null) : null;
        $schema = is_array($row) ? ($row['schema_name'] ?? null) : null;
        $name = is_array($row) ? ($row['display_name'] ?? null) : null;
        if (!is_string($id) || !is_string($slug) || !is_string($schema) || !is_string($name)) {
            self::fail('webprobe is missing');
        }

        return new TenantRecord($id, $slug, $schema, TenantRecord::roleFor($slug, $schema), $name);
    }

    private function connect(string $user, string $password): PDO
    {
        return new PDO(
            'pgsql:host=' . $this->env('STALL_DB_HOST') . ';port=' . $this->env('STALL_DB_PORT') . ';dbname=' . $this->env('STALL_DB_NAME'),
            $user,
            $password,
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC]
        );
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
