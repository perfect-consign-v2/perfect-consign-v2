<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Backup;

use PerfectConsign\Feature\Backup\BackupConnection;
use PerfectConsign\Feature\Backup\BackupException;
use PerfectConsign\Feature\Backup\CommandProcess;
use PerfectConsign\Feature\Backup\PostgresTools;
use PHPUnit\Framework\TestCase;
use ReflectionMethod;
use Psr\Log\AbstractLogger;
use Psr\Log\NullLogger;

final class PostgresToolsTest extends TestCase
{
    public function testAnInvalidContainerNameIsRefused(): void
    {
        $before = $this->passwordFiles();
        $previous = getenv('STALL_PG_DUMP');
        putenv('STALL_PG_DUMP=docker:bad name');
        try {
            $tools = new PostgresTools(new CommandProcess(new NullLogger()));
            $tools->pgDump(
                new BackupConnection('127.0.0.1', '5436', 'consign', 'stall', 'secret'),
                ['--schema-only'],
                sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-unused.sql'
            );
            self::fail('an invalid container was accepted');
        } catch (BackupException $error) {
            self::assertSame('STALL_PG_DUMP container name is invalid', $error->getMessage());
        } finally {
            if (is_string($previous) && $previous !== '') {
                putenv('STALL_PG_DUMP=' . $previous);
            }
        }
        self::assertSame($before, $this->passwordFiles());
    }

    public function testTheChildGetsOnlyWhatTheClientNeeds(): void
    {
        $child = PostgresTools::childEnvironment([
            'Path' => 'C:\\Program Files\\PostgreSQL\\18\\bin',
            'SystemRoot' => 'C:\\Windows',
            'TEMP' => 'C:\\Temp',
            'LANG' => 'en_US.UTF-8',
            'LC_ALL' => 'C.UTF-8',
            'HOME' => '/home/stall',
            'PGSSLMODE' => 'verify-full',
            'DOCKER_HOST' => 'npipe:////./pipe/docker_engine',
            'PGPASSWORD' => 'the-parent-password',
            'PGPASSFILE' => '/home/stall/.pgpass',
            'STALL_DB_PASSWORD' => 'owner-secret',
            'STALL_APP_PASSWORD' => 'app-secret',
            'STALL_SMTP_PASSWORD' => 'mail-secret',
            'STALL_SOURCE_DB_PASSWORD' => 'source-secret',
            'STALL_POSTMARK_TOKEN' => 'mail-token',
        ], 'this-connection');

        self::assertSame([
            'Path' => 'C:\\Program Files\\PostgreSQL\\18\\bin',
            'SystemRoot' => 'C:\\Windows',
            'TEMP' => 'C:\\Temp',
            'LANG' => 'en_US.UTF-8',
            'LC_ALL' => 'C.UTF-8',
            'HOME' => '/home/stall',
            'PGSSLMODE' => 'verify-full',
            'DOCKER_HOST' => 'npipe:////./pipe/docker_engine',
            'PGPASSWORD' => 'this-connection',
        ], $child);
    }

    public function testAnEmptyPsqlSettingUsesTheSiblingName(): void
    {
        $previous = getenv('STALL_PSQL');
        putenv('STALL_PSQL=');
        try {
            $binary = new ReflectionMethod(PostgresTools::class, 'psqlBinary');
            $tools = new PostgresTools(new CommandProcess(new NullLogger()));
            self::assertSame('psql', $binary->invoke($tools, 'C:\\missing\\pg_dump'));
        } finally {
            if (is_string($previous) && $previous !== '') {
                putenv('STALL_PSQL=' . $previous);
            } else {
                putenv('STALL_PSQL');
            }
        }
    }

    public function testAMissingContainerStillRemovesThePasswordFile(): void
    {
        $before = $this->passwordFiles();
        $previous = getenv('STALL_PG_DUMP');
        putenv('STALL_PG_DUMP=docker:not-a-real-container');
        try {
            $tools = new PostgresTools(new CommandProcess(new NullLogger()));
            $tools->pgDump(
                new BackupConnection('127.0.0.1', '5436', 'consign', 'stall', 'secret'),
                ['--schema-only'],
                sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-unused.sql'
            );
            self::fail('a missing container was accepted');
        } catch (BackupException $error) {
            self::assertSame('The backup could not be taken.', $error->getMessage());
        } finally {
            if (is_string($previous) && $previous !== '') {
                putenv('STALL_PG_DUMP=' . $previous);
            }
        }
        self::assertSame($before, $this->passwordFiles());
    }

    public function testAnUnsetDumpSettingUsesTheToolName(): void
    {
        $previous = getenv('STALL_PG_DUMP');
        putenv('STALL_PG_DUMP');
        try {
            $tools = new PostgresTools(new CommandProcess(new NullLogger()));
            $tools->pgDump(
                new BackupConnection('127.0.0.1', '5436', 'consign', 'stall', 'secret'),
                ['--version'],
                sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-unused.sql'
            );
            self::fail('pg_dump was accepted without a configured binary');
        } catch (BackupException $error) {
            self::assertSame('The backup could not be taken.', $error->getMessage());
        } finally {
            if (is_string($previous) && $previous !== '') {
                putenv('STALL_PG_DUMP=' . $previous);
            }
        }
    }

    public function testPsqlUsesTheConfiguredSiblingBinary(): void
    {
        $previousDump = getenv('STALL_PG_DUMP');
        $previousPsql = getenv('STALL_PSQL');
        putenv('STALL_PG_DUMP=' . PHP_BINARY);
        putenv('STALL_PSQL=' . PHP_BINARY);
        $log = new ToolLog();
        try {
            $tools = new PostgresTools(new CommandProcess($log));
            $sql = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-psql-' . bin2hex(random_bytes(4)) . '.sql';
            if (file_put_contents($sql, 'select 1;') === false) {
                self::fail('could not write a psql input');
            }
            try {
                $tools->psql(new BackupConnection('127.0.0.1', '5436', 'consign', 'stall', 'secret'), $sql);
            } finally {
                if (is_file($sql)) {
                    unlink($sql);
                }
            }
            self::fail('php was accepted as psql');
        } catch (BackupException $error) {
            self::assertSame('The backup could not be taken.', $error->getMessage());
            self::assertSame(PHP_BINARY, $log->tool);
        } finally {
            if (is_string($previousDump) && $previousDump !== '') {
                putenv('STALL_PG_DUMP=' . $previousDump);
            } else {
                putenv('STALL_PG_DUMP');
            }
            if (is_string($previousPsql) && $previousPsql !== '') {
                putenv('STALL_PSQL=' . $previousPsql);
            } else {
                putenv('STALL_PSQL');
            }
        }
    }

    public function testALocalBinaryIsNotTreatedAsDocker(): void
    {
        $previous = getenv('STALL_PG_DUMP');
        putenv('STALL_PG_DUMP=' . PHP_BINARY);
        $log = new ToolLog();
        try {
            $tools = new PostgresTools(new CommandProcess($log));
            $tools->pgDump(
                new BackupConnection('127.0.0.1', '5436', 'consign', 'stall', 'secret'),
                ['--version'],
                sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-unused.sql'
            );
            self::fail('php was accepted as pg_dump');
        } catch (BackupException $error) {
            self::assertSame('The backup could not be taken.', $error->getMessage());
            self::assertSame(PHP_BINARY, $log->tool);
        } finally {
            if (is_string($previous) && $previous !== '') {
                putenv('STALL_PG_DUMP=' . $previous);
            }
        }
    }

    /**
     * @return list<string>
     */
    private function passwordFiles(): array
    {
        $found = [];
        foreach (['stall-pg-*', 'sta*.tmp'] as $pattern) {
            $matches = glob(sys_get_temp_dir() . DIRECTORY_SEPARATOR . $pattern);
            if (!is_array($matches)) {
                continue;
            }
            foreach ($matches as $match) {
                $found[$match] = $match;
            }
        }
        $files = array_values($found);
        sort($files);

        return $files;
    }
}

final class ToolLog extends AbstractLogger
{
    public string $tool = '';

    /**
     * @param mixed $level
     * @param array<string, mixed> $context
     */
    public function log($level, string|\Stringable $message, array $context = []): void
    {
        $tool = $context['tool'] ?? '';
        $this->tool = is_string($tool) ? $tool : '';
    }
}
