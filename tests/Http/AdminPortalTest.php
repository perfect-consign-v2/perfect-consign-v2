<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Http;

use PerfectConsign\Tests\Support\AdminDoor;
use PDO;
use PerfectConsign\Feature\Password\PasswordChoice;
use PerfectConsign\Feature\Password\ResetNotice;
use PerfectConsign\Tests\Support\FormClient;
use PerfectConsign\Tests\Support\ProbeMall;
use PerfectConsign\Tests\Support\ProbeServer;
use PHPUnit\Framework\TestCase;

final class AdminPortalTest extends TestCase
{
    private const ADMIN_EMAIL = 'platform-admin@example.test';

    private const ADMIN_PASSWORD = 'admin-pass-1';

    public function testAdminPortalLoginListEnterAndDelete(): void
    {
        $root = dirname(__DIR__, 2);
        ProbeMall::ensure($root);
        $pdo = $this->adminPdo();
        $this->seedAdmin($pdo);
        $slug = 'admintest';
        $this->ensureDisposableTenant($root, $pdo, $slug);
        $server = ProbeServer::startIsolated($root);
        try {
            $client = new FormClient($server->baseUrl());
            $login = $client->get(AdminDoor::path('/login'));
            self::assertSame(200, $login->status);
            self::assertStringContainsString('Platform admin', $login->body);

            $refused = $client->post(AdminDoor::path('/login'), [
                'email' => self::ADMIN_EMAIL,
                'password' => 'wrong-password',
            ]);
            self::assertStringContainsString('That email or password is wrong.', $refused->body);

            $step = \PerfectConsign\Feature\Admin\Mfa\Totp::stepForTime(time());
            $signedIn = AdminDoor::signIn($client, self::ADMIN_EMAIL, self::ADMIN_PASSWORD, $step);
            self::assertSame(200, $signedIn->status);
            self::assertStringContainsString('Tenants', $signedIn->body);
            self::assertStringContainsString(ProbeMall::SLUG, $signedIn->body);
            self::assertStringContainsString($slug, $signedIn->body);
            self::assertMatchesRegularExpression(
                '/action="' . preg_quote(AdminDoor::path('/tenants/' . $slug . '/enter'), '/') . '"[^>]*target="_blank"/',
                $signedIn->body,
            );

            $audit = $client->get(AdminDoor::path('/audit'));
            self::assertStringContainsString('admin.sign_in', $audit->body);

            $ownerId = $this->match(
                $signedIn->body,
                '#name="owner_id" value="([0-9a-fA-F-]{36})"#'
            );
            $enterOwner = $client->post(AdminDoor::path('/tenants/') . $slug . '/enter', [
                'role' => 'owner',
                'owner_id' => $ownerId,
            ]);
            self::assertSame(200, $enterOwner->status);
            self::assertStringContainsString('Sell', $enterOwner->body);

            $back = $client->get(AdminDoor::path('/tenants'));
            self::assertStringContainsString('Tenants', $back->body);
            $enterCashier = $client->post(AdminDoor::path('/tenants/') . $slug . '/enter', [
                'role' => 'cashier',
            ]);
            self::assertSame(200, $enterCashier->status);
            self::assertTrue(
                str_contains($enterCashier->body, 'Sell')
                || str_contains($enterCashier->body, 'register')
                || str_contains($enterCashier->body, 'Register')
                || str_contains($enterCashier->body, 'ticket')
            );

            $backAfterCashier = $client->get(AdminDoor::path('/tenants'));
            self::assertStringContainsString('Enter as manager', $backAfterCashier->body);
            $enterManager = $client->post(AdminDoor::path('/tenants/') . $slug . '/enter', [
                'role' => 'manager',
            ]);
            self::assertSame(200, $enterManager->status);
            self::assertStringContainsString('Manager', $enterManager->body);
            self::assertStringContainsString('Sell', $enterManager->body);
            self::assertStringContainsString('View payouts', $enterManager->body);
            self::assertStringContainsString('nav-group-label">People</div>', $enterManager->body);
            self::assertStringNotContainsString('nav-label">Staff</span>', $enterManager->body);
            self::assertStringNotContainsString('>Settings<', $enterManager->body);

            $client->get(AdminDoor::path('/tenants'));
            $refusedRole = $client->post(AdminDoor::path('/tenants/') . $slug . '/enter', [
                'role' => 'books',
            ]);
            self::assertStringContainsString('Choose owner, cashier, or manager.', $refusedRole->body);

            $loggedOutMall = $client->post('/' . $slug . '/logout', []);
            self::assertStringContainsString('Signed out.', $loggedOutMall->body);
            $adminAfterTenantLogout = $client->getWithoutRedirect(AdminDoor::path('/tenants'));
            self::assertTrue(
                in_array($adminAfterTenantLogout->status, [301, 302, 303], true)
                || str_contains($adminAfterTenantLogout->body, 'Platform admin')
                || str_contains($adminAfterTenantLogout->body, 'Sign in'),
                'admin should not stay signed in after tenant logout'
            );

            AdminDoor::signIn($client, self::ADMIN_EMAIL, self::ADMIN_PASSWORD, $step + 1);
            $tenantsAgain = $client->get(AdminDoor::path('/tenants'));
            $ownerIdAgain = $this->match(
                $tenantsAgain->body,
                '#name="owner_id" value="([0-9a-fA-F-]{36})"#'
            );
            $client->post(AdminDoor::path('/tenants/') . $slug . '/enter', [
                'role' => 'owner',
                'owner_id' => $ownerIdAgain,
            ]);
            $client->post(AdminDoor::path('/logout'), []);
            $mallAfterAdminLogout = $client->getWithoutRedirect('/' . $slug . '/dashboard');
            self::assertTrue(
                in_array($mallAfterAdminLogout->status, [301, 302, 303], true)
                || str_contains($mallAfterAdminLogout->body, 'Sign in')
                || str_contains($mallAfterAdminLogout->body, 'username'),
                'tenant session must end when admin logs out'
            );

            AdminDoor::waitUntilStep($step + 1);
            $again = AdminDoor::signIn($client, self::ADMIN_EMAIL, self::ADMIN_PASSWORD, $step + 2);
            self::assertStringContainsString('Tenants', $again->body);
            $deleteForm = $client->get(AdminDoor::path('/tenants/') . $slug . '/delete');
            self::assertStringContainsString('permanently deletes', $deleteForm->body);
            self::assertStringContainsString('Type the slug', $deleteForm->body);
            self::assertStringNotContainsString('Second admin email', $deleteForm->body);
            $wrong = $client->post(AdminDoor::path('/tenants/') . $slug . '/delete', [
                'confirm_slug' => 'not-' . $slug,
            ]);
            self::assertStringContainsString('Type the store slug exactly', $wrong->body);

            $deleted = $client->post(AdminDoor::path('/tenants/') . $slug . '/delete', [
                'confirm_slug' => $slug,
            ]);
            self::assertStringContainsString('Deleted ' . $slug, $deleted->body);
            $still = $pdo->prepare('SELECT 1 FROM platform.tenants WHERE slug = ?');
            $still->execute([$slug]);
            self::assertFalse($still->fetchColumn() !== false);

            $pdo->exec('DELETE FROM platform.admin_password_reset_requests');
            $client->get(AdminDoor::path('/forgot'));
            $unknown = $client->post(AdminDoor::path('/forgot'), ['email' => 'missing@example.test']);
            $known = $client->post(AdminDoor::path('/forgot'), ['email' => self::ADMIN_EMAIL]);
            self::assertStringContainsString(ResetNotice::SENT, $unknown->body);
            self::assertStringContainsString(ResetNotice::SENT, $known->body);

            file_put_contents(ProbeServer::mailFile(), '');
            $pdo->exec('DELETE FROM platform.admin_password_reset_requests');
            $client->postWithHeaders(AdminDoor::path('/forgot'), ['email' => self::ADMIN_EMAIL], ['Host: evil.example']);
            $mail = file_get_contents(ProbeServer::mailFile());
            self::assertIsString($mail);
            self::assertStringNotContainsString('evil.example', $mail);
            self::assertStringContainsString($server->baseUrl() . AdminDoor::path('/reset/'), $mail);
            self::assertStringNotContainsString('/' . 'admin/reset/', $mail);
            self::assertSame(1, preg_match_all('#' . preg_quote(AdminDoor::path('/reset/'), '#') . '([A-Za-z0-9_-]{43})#', $mail, $tokens));
            $resetPage = $client->get(AdminDoor::path('/reset/') . $tokens[1][0]);
            self::assertStringContainsString('Reset password', $resetPage->body);
            self::assertStringContainsString('New password', $resetPage->body);
        } finally {
            $server->stop();
            $this->cleanupDisposable($pdo, $slug);
        }
    }

    public function testAdminAppLogViewAndClear(): void
    {
        $root = dirname(__DIR__, 2);
        require_once $root . DIRECTORY_SEPARATOR . 'bin' . DIRECTORY_SEPARATOR . 'load-env.php';
        loadStallEnv($root . DIRECTORY_SEPARATOR . '.env');
        $pdo = $this->adminPdo();
        $this->seedAdmin($pdo);
        $logPath = $root . DIRECTORY_SEPARATOR . 'var' . DIRECTORY_SEPARATOR . 'log' . DIRECTORY_SEPARATOR . 'app.log';
        $directory = dirname($logPath);
        if (!is_dir($directory) && !mkdir($directory, 0700, true) && !is_dir($directory)) {
            self::fail('could not create log directory');
        }
        $prior = is_file($logPath) ? file_get_contents($logPath) : false;
        $marker = 'admin-log-http-' . bin2hex(random_bytes(6));
        self::assertNotFalse(file_put_contents($logPath, $marker . "\n", LOCK_EX));
        $server = ProbeServer::startIsolated($root);
        try {
            $client = new FormClient($server->baseUrl());
            AdminDoor::signIn($client, self::ADMIN_EMAIL, self::ADMIN_PASSWORD);
            $page = $client->get(AdminDoor::path('/log'));
            self::assertSame(200, $page->status);
            self::assertStringContainsString('App log', $page->body);
            self::assertStringContainsString('var/log/app.log', $page->body);
            self::assertStringContainsString($marker, $page->body);
            $cleared = $client->post(AdminDoor::path('/log/clear'), []);
            self::assertStringContainsString('Cleared application log', $cleared->body);
            self::assertStringNotContainsString($marker, $cleared->body);
            $after = file_get_contents($logPath);
            self::assertIsString($after);
            self::assertStringNotContainsString($marker, $after);
            self::assertStringContainsString('application log cleared', $after);
            $audit = $client->get(AdminDoor::path('/audit'));
            self::assertStringContainsString('app.log_clear', $audit->body);
        } finally {
            $server->stop();
            if ($prior === false) {
                if (is_file($logPath)) {
                    unlink($logPath);
                }
            } else {
                file_put_contents($logPath, $prior, LOCK_EX);
            }
        }
    }

    private function seedAdmin(PDO $pdo): void
    {
        $hash = (new PasswordChoice())->hash(self::ADMIN_PASSWORD);
        $statement = $pdo->prepare(
            'INSERT INTO platform.admins (id, email, password_hash)
             VALUES (uuidv7(), ?, ?)
             ON CONFLICT (email) DO UPDATE
                SET password_hash = EXCLUDED.password_hash,
                    credentials_version = platform.admins.credentials_version + 1'
        );
        $statement->execute([self::ADMIN_EMAIL, $hash]);
        AdminDoor::plant($pdo, self::ADMIN_EMAIL);
    }

    private function ensureDisposableTenant(string $root, PDO $pdo, string $slug): void
    {
        $found = $pdo->prepare('SELECT 1 FROM platform.tenants WHERE slug = ?');
        $found->execute([$slug]);
        if ($found->fetchColumn() !== false) {
            require_once $root . DIRECTORY_SEPARATOR . 'bin' . DIRECTORY_SEPARATOR . 'wipe-tenant.php';
            wipeTenant($pdo, $slug, $slug);
        }
        require_once $root . DIRECTORY_SEPARATOR . 'bin' . DIRECTORY_SEPARATOR . 'provision-tenant.php';
        $provisioner = new \TenantProvisioner($pdo, $root . DIRECTORY_SEPARATOR . 'sql');
        $schema = $provisioner->provision($slug, 'Admin Test', 'America/Los_Angeles');
        $hash = (new PasswordChoice())->hash('owner-pass-1');
        $owner = $pdo->prepare(
            'INSERT INTO platform.owners (id, tenant_id, username, password_hash, email)
             SELECT uuidv7(), id, ?, ?, ?
             FROM platform.tenants
             WHERE slug = ?
             ON CONFLICT (tenant_id, username) DO UPDATE
                SET password_hash = EXCLUDED.password_hash'
        );
        $owner->execute(['owner', $hash, 'owner@example.test', $slug]);
        $role = \PerfectConsign\Shared\Tenant\TenantRecord::roleFor($slug, $schema);
        $pdo->exec('SET ROLE ' . $role);
        try {
            $cashier = $pdo->prepare(
                'INSERT INTO ' . $schema . '.staff (username, display_name, password_hash, role, email)
                 VALUES (?, ?, ?, \'cashier\', ?)'
            );
            $cashier->execute([
                'cashier',
                'Cashier One',
                (new PasswordChoice())->hash('cashier-pass-1'),
                'cashier@example.test',
            ]);
            $manager = $pdo->prepare(
                'INSERT INTO ' . $schema . '.staff (username, display_name, password_hash, role, email)
                 VALUES (?, ?, ?, \'manager\', ?)'
            );
            $manager->execute([
                'manager',
                'Manager One',
                (new PasswordChoice())->hash('manager-pass-1'),
                'manager@example.test',
            ]);
        } finally {
            $pdo->exec('RESET ROLE');
        }
    }

    private function cleanupDisposable(PDO $pdo, string $slug): void
    {
        $found = $pdo->prepare('SELECT 1 FROM platform.tenants WHERE slug = ?');
        $found->execute([$slug]);
        if ($found->fetchColumn() === false) {
            return;
        }
        require_once dirname(__DIR__, 2) . DIRECTORY_SEPARATOR . 'bin' . DIRECTORY_SEPARATOR . 'wipe-tenant.php';
        wipeTenant($pdo, $slug, $slug);
    }

    private function adminPdo(): PDO
    {
        $host = getenv('STALL_DB_HOST');
        $port = getenv('STALL_DB_PORT');
        $name = getenv('STALL_DB_NAME');
        $user = getenv('STALL_DB_USER');
        $password = getenv('STALL_DB_PASSWORD');
        if (!is_string($host) || $host === '') {
            $host = '127.0.0.1';
        }
        if (!is_string($port) || $port === '') {
            $port = '5436';
        }
        if (!is_string($name) || $name === '') {
            $name = 'consign';
        }
        if (!is_string($user) || $user === '') {
            $user = 'stall';
        }
        if (!is_string($password) || $password === '') {
            $password = 'stall';
        }

        return new PDO(
            'pgsql:host=' . $host . ';port=' . $port . ';dbname=' . $name,
            $user,
            $password,
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
        );
    }

    private function match(string $html, string $pattern): string
    {
        self::assertSame(1, preg_match($pattern, $html, $match), $pattern);

        return $match[1];
    }
}
