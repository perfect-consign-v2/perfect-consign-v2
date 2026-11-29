<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Log;

use PerfectConsign\Shared\Log\PrivateLog;
use PHPUnit\Framework\TestCase;
use RuntimeException;

final class PrivateLogTest extends TestCase
{
    private string $root = '';

    protected function setUp(): void
    {
        $this->root = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-private-log-' . bin2hex(random_bytes(6));
        mkdir($this->root, 0777);
    }

    protected function tearDown(): void
    {
        $directory = $this->root . DIRECTORY_SEPARATOR . 'var' . DIRECTORY_SEPARATOR . 'log';
        foreach (glob($directory . DIRECTORY_SEPARATOR . '*') ?: [] as $file) {
            chmod($file, 0600);
            unlink($file);
        }
        foreach ([$directory, dirname($directory), $this->root] as $path) {
            if (is_dir($path)) {
                rmdir($path);
            }
        }
    }

    public function testALoggerWritesIntoAPrivateFileInAPrivateDirectory(): void
    {
        $logger = PrivateLog::logger($this->root, 'app.log');
        $logger->info('first line');

        $directory = $this->root . DIRECTORY_SEPARATOR . 'var' . DIRECTORY_SEPARATOR . 'log';
        $file = $directory . DIRECTORY_SEPARATOR . 'app.log';
        self::assertFileExists($file);
        self::assertStringContainsString('first line', (string) file_get_contents($file));
        if (PHP_OS_FAMILY !== 'Windows') {
            self::assertSame(PrivateLog::DIRECTORY_MODE, fileperms($directory) & 0777);
            self::assertSame(PrivateLog::FILE_MODE, fileperms($file) & 0777);
        }
    }

    public function testALooserFileLeftByAnOlderScriptIsTightened(): void
    {
        if (PHP_OS_FAMILY === 'Windows') {
            self::markTestSkipped('Windows has no POSIX file modes to tighten');
        }
        $directory = $this->root . DIRECTORY_SEPARATOR . 'var' . DIRECTORY_SEPARATOR . 'log';
        mkdir($directory, 0755, true);
        $file = $directory . DIRECTORY_SEPARATOR . 'probe.log';
        file_put_contents($file, '');
        chmod($file, 0644);

        PrivateLog::logger($this->root, 'probe.log');

        clearstatcache();
        self::assertSame(0700, fileperms($directory) & 0777);
        self::assertSame(0600, fileperms($file) & 0777);
    }

    public function testEnsureDirectoryMakesTheWholePathAndIsSafeToRepeat(): void
    {
        $directory = $this->root . DIRECTORY_SEPARATOR . 'var' . DIRECTORY_SEPARATOR . 'log';

        PrivateLog::ensureDirectory($directory);
        PrivateLog::ensureDirectory($directory);

        self::assertDirectoryExists($directory);
        if (PHP_OS_FAMILY !== 'Windows') {
            clearstatcache();
            self::assertSame(PrivateLog::DIRECTORY_MODE, fileperms($directory) & 0777);
        }
    }

    public function testEnsureFileCreatesAnEmptyFileAndKeepsAnExistingOne(): void
    {
        $directory = $this->root . DIRECTORY_SEPARATOR . 'var' . DIRECTORY_SEPARATOR . 'log';
        PrivateLog::ensureDirectory($directory);
        $file = $directory . DIRECTORY_SEPARATOR . 'worker.log';

        PrivateLog::ensureFile($file);
        self::assertFileExists($file);
        self::assertSame('', file_get_contents($file));

        file_put_contents($file, "kept line\n");
        PrivateLog::ensureFile($file);
        self::assertSame("kept line\n", file_get_contents($file));
        if (PHP_OS_FAMILY !== 'Windows') {
            clearstatcache();
            self::assertSame(PrivateLog::FILE_MODE, fileperms($file) & 0777);
        }
    }

    public function testAFileInAMissingDirectoryIsRefused(): void
    {
        $file = $this->root . DIRECTORY_SEPARATOR . 'var' . DIRECTORY_SEPARATOR . 'log' . DIRECTORY_SEPARATOR . 'missing.log';

        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('the log file could not be created');
        set_error_handler(static fn (): bool => true);
        try {
            PrivateLog::ensureFile($file);
        } finally {
            restore_error_handler();
        }
    }

    public function testADirectoryThatCannotBeMadeIsRefused(): void
    {
        $blocker = $this->root . DIRECTORY_SEPARATOR . 'var';
        file_put_contents($blocker, 'not a directory');

        set_error_handler(static fn (): bool => true);
        try {
            PrivateLog::ensureDirectory($blocker . DIRECTORY_SEPARATOR . 'log');
            self::fail('a log directory was made under a file');
        } catch (RuntimeException $error) {
            self::assertSame('the log directory could not be created', $error->getMessage());
        } finally {
            restore_error_handler();
            unlink($blocker);
        }
    }

    public function testANameThatIsNotALogFileIsRefused(): void
    {
        foreach (['../app.log', 'app.txt', 'App.log', '.log'] as $name) {
            try {
                PrivateLog::logger($this->root, $name);
                self::fail($name . ' was accepted as a log file name');
            } catch (RuntimeException $error) {
                self::assertSame('the log file name is not a log file name', $error->getMessage());
            }
        }
        self::assertDirectoryDoesNotExist($this->root . DIRECTORY_SEPARATOR . 'var');
    }
}
