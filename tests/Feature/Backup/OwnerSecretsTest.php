<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Backup;

use PDO;
use PDOStatement;
use PerfectConsign\Feature\Backup\BackupException;
use PerfectConsign\Feature\Backup\BackupManifest;
use PerfectConsign\Feature\Backup\OwnerRestore;
use PerfectConsign\Feature\Backup\OwnerRows;
use PerfectConsign\Feature\Backup\OwnerSecrets;
use PerfectConsign\Feature\Backup\PlatformSnapshot;
use PHPUnit\Framework\TestCase;

final class OwnerSecretsTest extends TestCase
{
    private const HASH_A = '$2y$12$abcdefghijklmnopqrstuuJ7d1H2x0yQ9kq0b5bq0ZlqGQbQ4ZrX2';

    private const HASH_B = '$argon2id$v=19$m=65536,t=4,p=1$c2FsdHNhbHQ$aGFzaGhhc2hoYXNo';

    public function testAPlatformCopyRestoresEveryOwnerWithTheWholeRow(): void
    {
        $snapshot = new PlatformSnapshot();
        $manifest = $snapshot->manifest('backup-1', '2026-11-28T00:00:00Z', $this->tenant(), $this->owners(), '18.6', str_repeat('ab', 32), OwnerSecrets::Kept);

        self::assertSame($this->owners(), OwnerRows::fromManifest(BackupManifest::fields($manifest)));
        $sql = $snapshot->platformSql($this->quoting(), $this->tenant(), $this->owners(), OwnerSecrets::Kept);
        self::assertStringContainsString("'" . self::HASH_A . "'", $sql);
        self::assertStringContainsString("'" . self::HASH_B . "'", $sql);
        self::assertStringContainsString("'ada@mall.test', 4, true, '2026-01-02 03:04:05+00'", $sql);
        self::assertStringContainsString('NULL, 1, false, NULL', $sql);
    }

    public function testAnOwnerDownloadCarriesNoPasswordHash(): void
    {
        $snapshot = new PlatformSnapshot();
        $manifest = $snapshot->manifest('backup-1', '2026-11-28T00:00:00Z', $this->tenant(), $this->owners(), '18.6', str_repeat('ab', 32), OwnerSecrets::Withheld);
        $sql = $snapshot->platformSql($this->quoting(), $this->tenant(), $this->owners(), OwnerSecrets::Withheld);

        foreach ([$manifest, $sql] as $text) {
            self::assertStringNotContainsString(self::HASH_A, $text);
            self::assertStringNotContainsString(self::HASH_B, $text);
            self::assertStringNotContainsString('password_hash=', $manifest);
        }
        self::assertStringContainsString('owner_secrets=withheld', $manifest);
        self::assertStringContainsString('owner.0.email=ada@mall.test', $manifest);
        self::assertStringContainsString('owner.1.username=bea', $manifest);
        self::assertStringContainsString("'ada', '!', '2026-01-01 00:00:00+00', 'ada@mall.test', 5, true", $sql);
        self::assertStringContainsString("'bea', '!', '2026-01-03 00:00:00+00', NULL, 2, false", $sql);
        self::assertFalse(password_verify('', PlatformSnapshot::LOCKED_PASSWORD));
        self::assertFalse(password_verify('!', PlatformSnapshot::LOCKED_PASSWORD));

        $this->expectException(BackupException::class);
        $this->expectExceptionMessage('this backup does not carry the owner sign-ins');
        OwnerRows::fromManifest(BackupManifest::fields($manifest));
    }

    public function testAManifestWithAMissingOrBrokenOwnerIsRefused(): void
    {
        $snapshot = new PlatformSnapshot();
        $fields = BackupManifest::fields(
            $snapshot->manifest('backup-1', '2026-11-28T00:00:00Z', $this->tenant(), $this->owners(), '18.6', str_repeat('ab', 32), OwnerSecrets::Kept)
        );
        $cases = [
            'owner 1 in the backup is not a whole owner' => array_diff_key($fields, ['owner.1.password_hash' => true]),
            'owner 0 in the backup is not a whole owner' => array_merge($fields, ['owner.0.can_sign_in' => 'yes']),
            'the backup does not say how many owners it has' => array_diff_key($fields, ['owner_count' => true]),
        ];
        $more = $fields;
        $more['owner_count'] = '3';
        $cases['owner 2 in the backup is not a whole owner'] = $more;
        foreach ($cases as $message => $broken) {
            try {
                OwnerRows::fromManifest($broken);
                self::fail('a broken manifest was restored');
            } catch (BackupException $error) {
                self::assertSame($message, $error->getMessage());
            }
        }
    }

    public function testAManifestLineThatIsNotAFieldIsRefused(): void
    {
        foreach (["slug=mall\nnot a field\n", "slug=mall\nslug=other\n", "Slug=mall\n"] as $text) {
            try {
                BackupManifest::fields($text);
                self::fail('a broken manifest was read');
            } catch (BackupException $error) {
                self::assertSame('The backup manifest is not a manifest.', $error->getMessage());
            }
        }
        self::assertSame(['slug' => 'mall', 'owner.0.email' => ''], BackupManifest::fields("slug=mall\r\nowner.0.email=\r\n"));
    }

    public function testARestoreInsertsEveryOwnerInOneTransaction(): void
    {
        $executed = [];
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('execute')->willReturnCallback(static function (?array $params = null) use (&$executed): bool {
            $executed[] = $params;

            return true;
        });
        $pdo = $this->createMock(PDO::class);
        $pdo->expects($this->once())->method('beginTransaction')->willReturn(true);
        $pdo->expects($this->once())->method('commit')->willReturn(true);
        $pdo->expects($this->never())->method('rollBack');
        $pdo->method('prepare')->willReturn($statement);

        OwnerRestore::replace($pdo, 'tenant-1', $this->owners());

        self::assertSame([
            ['tenant-1'],
            ['01900000-0000-7000-8000-0000000000a1', 'tenant-1', 'ada', self::HASH_A, '2026-01-01 00:00:00+00', 'ada@mall.test', '4', 'true', '2026-01-02 03:04:05+00'],
            ['01900000-0000-7000-8000-0000000000b2', 'tenant-1', 'bea', self::HASH_B, '2026-01-03 00:00:00+00', null, '1', 'false', null],
        ], $executed);
    }

    public function testAFailedOwnerInsertLeavesTheOldOwners(): void
    {
        $calls = 0;
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('execute')->willReturnCallback(static function () use (&$calls): bool {
            $calls++;
            if ($calls === 3) {
                throw new \PDOException('duplicate key value violates unique constraint "owners_email_key"');
            }

            return true;
        });
        $open = false;
        $pdo = $this->createMock(PDO::class);
        $pdo->method('beginTransaction')->willReturnCallback(static function () use (&$open): bool {
            $open = true;

            return true;
        });
        $pdo->method('inTransaction')->willReturnCallback(static function () use (&$open): bool {
            return $open;
        });
        $pdo->expects($this->once())->method('rollBack')->willReturnCallback(static function () use (&$open): bool {
            $open = false;

            return true;
        });
        $pdo->expects($this->never())->method('commit');
        $pdo->method('prepare')->willReturn($statement);

        try {
            OwnerRestore::replace($pdo, 'tenant-1', $this->owners());
            self::fail('a failed insert was committed');
        } catch (\PDOException $error) {
            self::assertStringContainsString('owners_email_key', $error->getMessage());
        }
        self::assertFalse($open);
    }

    public function testARestoreWithNoOwnerIsRefusedBeforeItDeletesAnyone(): void
    {
        $pdo = $this->createMock(PDO::class);
        $pdo->expects($this->never())->method('beginTransaction');
        $pdo->expects($this->never())->method('prepare');
        $this->expectException(BackupException::class);
        OwnerRestore::replace($pdo, 'tenant-1', []);
    }

    public function testAReleasedOwnerKeepsOrLocksOnlyThePassword(): void
    {
        $owner = $this->owners()[0];

        self::assertSame($owner, PlatformSnapshot::released($owner, OwnerSecrets::Kept));

        $withheld = PlatformSnapshot::released($owner, OwnerSecrets::Withheld);
        self::assertSame(PlatformSnapshot::LOCKED_PASSWORD, $withheld['password_hash']);
        self::assertFalse(password_verify('anything', $withheld['password_hash']));
        self::assertSame($owner['credentials_version'] + 1, $withheld['credentials_version']);
        $rest = $withheld;
        unset($rest['password_hash'], $rest['credentials_version']);
        $before = $owner;
        unset($before['password_hash'], $before['credentials_version']);
        self::assertSame($before, $rest);
    }

    /**
     * @return array{id: string, slug: string, schema: string, display_name: string, created_at: string}
     */
    private function tenant(): array
    {
        return [
            'id' => '01900000-0000-7000-8000-0000000000ff',
            'slug' => 'mall',
            'schema' => 'tenant_' . str_repeat('ab', 16),
            'display_name' => 'Mall',
            'created_at' => '2026-01-01 00:00:00+00',
        ];
    }

    /**
     * @return list<array{id: string, username: string, password_hash: string, created_at: string, email: ?string, credentials_version: int, can_sign_in: bool, email_verified_at: ?string}>
     */
    private function owners(): array
    {
        return [
            [
                'id' => '01900000-0000-7000-8000-0000000000a1',
                'username' => 'ada',
                'password_hash' => self::HASH_A,
                'created_at' => '2026-01-01 00:00:00+00',
                'email' => 'ada@mall.test',
                'credentials_version' => 4,
                'can_sign_in' => true,
                'email_verified_at' => '2026-01-02 03:04:05+00',
            ],
            [
                'id' => '01900000-0000-7000-8000-0000000000b2',
                'username' => 'bea',
                'password_hash' => self::HASH_B,
                'created_at' => '2026-01-03 00:00:00+00',
                'email' => null,
                'credentials_version' => 1,
                'can_sign_in' => false,
                'email_verified_at' => null,
            ],
        ];
    }

    private function quoting(): PDO
    {
        $pdo = $this->createStub(PDO::class);
        $pdo->method('quote')->willReturnCallback(static fn (string $value): string => "'" . str_replace("'", "''", $value) . "'");

        return $pdo;
    }
}
