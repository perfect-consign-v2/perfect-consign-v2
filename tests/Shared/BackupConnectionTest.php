<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared;

use PerfectConsign\Feature\Backup\BackupConnection;
use PerfectConsign\Feature\Backup\BackupException;
use PHPUnit\Framework\TestCase;

final class BackupConnectionTest extends TestCase
{
    public function testTheLocalBackupConnectionReadsTheEnvironment(): void
    {
        $this->fill('PC2_DB_USER', 'pc2');
        $this->fill('PC2_DB_PASSWORD', 'pc2');
        $backup = BackupConnection::backupLogin();
        $admin = BackupConnection::admin();
        self::assertNotSame('', $backup->password);
        self::assertNotSame('', $admin->user);
        self::assertIsBool($backup->isLocalRestoreTarget());
        $local = new BackupConnection('localhost', '5436', 'consign', 'pc2', 'pc2');
        self::assertTrue($local->isLocalRestoreTarget());
        $loopback = new BackupConnection('127.0.0.1', '5436', 'consign', 'pc2', 'pc2');
        self::assertTrue($loopback->isLocalRestoreTarget());
        $remote = new BackupConnection('127.0.0.1', '5432', 'consign', 'pc2', 'pc2');
        self::assertFalse($remote->isLocalRestoreTarget());
        $elsewhere = new BackupConnection('db.example', '5436', 'consign', 'pc2', 'pc2');
        self::assertFalse($elsewhere->isLocalRestoreTarget());
        $this->refused('bad host', '5436', 'consign', 'pc2', 'pc2');
        $this->refused('127.0.0.1', 'port', 'consign', 'pc2', 'pc2');
        $this->refused('127.0.0.1', '5436', '9bad', 'pc2', 'pc2');
        $this->refused('127.0.0.1', '5436', 'consign', 'bad user', 'pc2');
        $this->refused('127.0.0.1', '5436', 'consign', 'pc2', '');
        $this->refused('127.0.0.1', '5436', 'consign', 'pc2', "pc2\n");
        $this->fill('PC2_SOURCE_DB_HOST', (string) getenv('PC2_DB_HOST'));
        $this->fill('PC2_SOURCE_DB_PORT', (string) getenv('PC2_DB_PORT'));
        $this->fill('PC2_SOURCE_DB_NAME', (string) getenv('PC2_DB_NAME'));
        $this->fill('PC2_SOURCE_DB_PASSWORD', (string) getenv('PC2_BACKUP_PASSWORD'));
        self::assertNotSame('', BackupConnection::sourceBackup()->password);
        $this->blank('PC2_DB_USER');
        $this->blank('PC2_DB_HOST');
        $this->blank('PC2_DB_PORT');
        $this->blank('PC2_DB_NAME');
        $this->blank('PC2_BACKUP_PASSWORD');
    }

    private function blank(string $key): void
    {
        $previous = $this->current($key);
        putenv($key . '=');
        try {
            if ($key === 'PC2_DB_USER') {
                BackupConnection::admin();
            } else {
                BackupConnection::backupLogin();
            }
            self::fail($key . ' was accepted when blank');
        } catch (BackupException $error) {
            if ($key === 'PC2_DB_USER') {
                self::assertSame('PC2_DB_USER is required', $error->getMessage());
            } else {
                self::assertStringContainsString($key, $error->getMessage());
                self::assertStringContainsString('are required', $error->getMessage());
            }
        } finally {
            if (is_string($previous) && $previous !== '') {
                putenv($key . '=' . $previous);
            } else {
                putenv($key);
            }
        }
    }

    private function current(string $key): string|false
    {
        $value = getenv($key);
        if (is_string($value) && $value !== '') {
            return $value;
        }
        if (isset($_SERVER[$key]) && is_string($_SERVER[$key]) && $_SERVER[$key] !== '') {
            return $_SERVER[$key];
        }
        if (isset($_ENV[$key]) && is_string($_ENV[$key]) && $_ENV[$key] !== '') {
            return $_ENV[$key];
        }

        return false;
    }

    private function refused(string $host, string $port, string $database, string $user, string $password): void
    {
        try {
            new BackupConnection($host, $port, $database, $user, $password);
            self::fail('an invalid backup connection was accepted');
        } catch (BackupException) {
            self::assertTrue(true);
        }
    }

    private function fill(string $key, string $value): void
    {
        $current = getenv($key);
        if (is_string($current) && $current !== '') {
            return;
        }
        putenv($key . '=' . $value);
    }
}
