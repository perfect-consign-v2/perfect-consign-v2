<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Integration\Backup;

use PDO;
use PerfectConsign\Feature\Backup\BackupException;
use PerfectConsign\Feature\Backup\BackupManifest;
use PerfectConsign\Feature\Backup\OwnerRestore;
use PerfectConsign\Feature\Backup\OwnerRows;
use PerfectConsign\Feature\Backup\OwnerSecrets;
use PerfectConsign\Feature\Backup\PlatformSnapshot;
use PerfectConsign\Tests\Support\ProbeMall;
use PHPUnit\Framework\TestCase;

final class PlatformSnapshotTest extends TestCase
{
    public function testTheSnapshotNamesTheMallAndItsOwners(): void
    {
        ProbeMall::ensure(dirname(__DIR__, 3));
        $pdo = $this->connection();
        $snapshot = new PlatformSnapshot();
        $tenant = $snapshot->tenant($pdo, ProbeMall::SLUG);
        $owners = $snapshot->owners($pdo, $tenant['id']);
        $sql = $snapshot->platformSql($pdo, $tenant, $owners, OwnerSecrets::Kept);
        $bare = $snapshot->platformSql($pdo, $tenant, [], OwnerSecrets::Kept);
        $manifest = $snapshot->manifest(
            '00000000-0000-7000-8000-0000000000aa',
            '2026-10-07T00:00:00Z',
            $tenant,
            $owners,
            '16.10',
            str_repeat('ab', 32),
            OwnerSecrets::Kept,
        );
        $withoutOwner = $snapshot->manifest(
            '00000000-0000-7000-8000-0000000000aa',
            '2026-10-07T00:00:00Z',
            $tenant,
            [],
            '16.10',
            str_repeat('ab', 32),
            OwnerSecrets::Withheld,
        );
        self::assertNotSame([], $owners);
        self::assertSame($owners, OwnerRows::fromManifest(BackupManifest::fields($manifest)));
        $download = $snapshot->platformSql($pdo, $tenant, $owners, OwnerSecrets::Withheld);
        foreach ($owners as $owner) {
            self::assertNotNull($owner['email']);
            self::assertStringContainsString($owner['email'], $download);
            self::assertStringNotContainsString($owner['password_hash'], $download);
        }

        self::assertSame(ProbeMall::SLUG, $tenant['slug']);
        self::assertStringContainsString('INSERT INTO platform.tenants', $sql);
        self::assertStringNotContainsString('platform.owners', $bare);
        self::assertStringContainsString('slug=' . ProbeMall::SLUG, $manifest);
        self::assertStringContainsString('owner_count=0', $withoutOwner);
        self::assertSame([], $snapshot->owners($pdo, '00000000-0000-7000-8000-0000000000bb'));
        if ($owners !== []) {
            self::assertStringContainsString('INSERT INTO platform.owners', $sql);
            self::assertStringContainsString('owner.0.username=' . $owners[0]['username'], $manifest);
            self::assertStringContainsString('owner_count=' . (string) count($owners), $manifest);
        }
        $this->expectException(BackupException::class);
        $snapshot->tenant($pdo, 'missing-mall');
    }

    public function testAnOwnerRestoreIsEveryRowOrNone(): void
    {
        ProbeMall::ensure(dirname(__DIR__, 3));
        $pdo = $this->connection();
        $snapshot = new PlatformSnapshot();
        $tenant = $snapshot->tenant($pdo, ProbeMall::SLUG);
        $before = $snapshot->owners($pdo, $tenant['id']);
        self::assertNotSame([], $before);
        try {
            $restored = $before;
            $restored[] = [
                'id' => '01900000-0000-7000-8000-00000000c0c0',
                'username' => 'pulled-co-owner',
                'password_hash' => password_hash('pulled', PASSWORD_DEFAULT),
                'created_at' => '2026-10-07 00:00:00+00',
                'email' => 'pulled-co-owner@example.test',
                'credentials_version' => 3,
                'can_sign_in' => false,
                'email_verified_at' => null,
            ];
            OwnerRestore::replace($pdo, $tenant['id'], $restored);
            $after = $snapshot->owners($pdo, $tenant['id']);
            self::assertCount(count($before) + 1, $after);
            $added = array_values(array_filter($after, static fn (array $owner): bool => $owner['username'] === 'pulled-co-owner'));
            self::assertCount(1, $added);
            self::assertSame('pulled-co-owner@example.test', $added[0]['email']);
            self::assertSame(3, $added[0]['credentials_version']);
            self::assertFalse($added[0]['can_sign_in']);
            self::assertNull($added[0]['email_verified_at']);

            $clash = $restored;
            $clash[] = array_merge($restored[count($restored) - 1], ['id' => '01900000-0000-7000-8000-00000000c0c1', 'username' => 'pulled-twin']);
            try {
                OwnerRestore::replace($pdo, $tenant['id'], $clash);
                self::fail('two owners with one email were restored');
            } catch (\PDOException) {
            }
            self::assertSame($after, $snapshot->owners($pdo, $tenant['id']));
        } finally {
            OwnerRestore::replace($pdo, $tenant['id'], $before);
        }
        self::assertSame($before, $snapshot->owners($pdo, $tenant['id']));
    }

    private function connection(): PDO
    {
        return new PDO(
            'pgsql:host=' . $this->env('STALL_DB_HOST') . ';port=' . $this->env('STALL_DB_PORT') . ';dbname=' . $this->env('STALL_DB_NAME'),
            $this->env('STALL_DB_USER'),
            $this->env('STALL_DB_PASSWORD'),
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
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
