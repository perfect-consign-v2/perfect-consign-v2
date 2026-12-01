<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Http;

use PerfectConsign\Shared\Http\EnvFile;
use PerfectConsign\Shared\Http\EnvScope;
use PHPUnit\Framework\TestCase;
use RecursiveDirectoryIterator;
use RecursiveIteratorIterator;
use SplFileInfo;

final class EnvScopeTest extends TestCase
{
    private const FILE = "APP_ENV=production\nSTALL_APP_PASSWORD=web\nSTALL_DB_USER=stall\n"
        . "STALL_DB_PASSWORD=owner\nSTALL_WORKER_PASSWORD=worker\nSTALL_PLATFORM_ADMIN_PASSWORD=plant\n"
        . "STALL_OWNER_PASSWORD=demo\nSTALL_SOURCE_DB_PASSWORD=source\nSTALL_ALLOW_TENANT_RESET=1\n";

    /** @var array<string, string|false> */
    private array $saved = [];

    protected function setUp(): void
    {
        foreach (['APP_ENV', 'STALL_ALLOW_TENANT_RESET'] as $key) {
            $this->saved[$key] = getenv($key);
            putenv($key);
        }
    }

    protected function tearDown(): void
    {
        foreach ($this->saved as $key => $value) {
            putenv($value === false ? $key : $key . '=' . $value);
        }
    }

    public function testAProductionWebProcessKeepsNoOperatorPassword(): void
    {
        $kept = EnvScope::web(EnvFile::parse(self::FILE));

        self::assertSame(['APP_ENV', 'STALL_APP_PASSWORD', 'STALL_ALLOW_TENANT_RESET'], array_keys($kept));
    }

    public function testLocalResetAddsTheLocalOwnerLoginAndNothingElse(): void
    {
        $kept = EnvScope::web(EnvFile::parse(str_replace('APP_ENV=production', 'APP_ENV=local', self::FILE)));

        self::assertSame('stall', $kept['STALL_DB_USER'] ?? null);
        self::assertSame('owner', $kept['STALL_DB_PASSWORD'] ?? null);
        self::assertSame('demo', $kept['STALL_OWNER_PASSWORD'] ?? null);
        self::assertArrayNotHasKey('STALL_WORKER_PASSWORD', $kept);
        self::assertArrayNotHasKey('STALL_PLATFORM_ADMIN_PASSWORD', $kept);
        self::assertArrayNotHasKey('STALL_SOURCE_DB_PASSWORD', $kept);
    }

    public function testTheProcessEnvironmentDecidesBeforeTheFile(): void
    {
        putenv('APP_ENV=production');
        $kept = EnvScope::web(EnvFile::parse(str_replace('APP_ENV=production', 'APP_ENV=local', self::FILE)));

        self::assertArrayNotHasKey('STALL_DB_PASSWORD', $kept);
    }

    public function testApplyWebLoadsOnlyWebKeys(): void
    {
        $keys = ['STALL_MAIL_FROM', 'STALL_SOURCE_DB_PASSWORD'];
        $before = [];
        foreach ($keys as $key) {
            $before[$key] = getenv($key);
            putenv($key);
        }
        $path = tempnam(sys_get_temp_dir(), 'env');
        self::assertIsString($path);
        try {
            file_put_contents($path, "STALL_MAIL_FROM=desk@example.test\nSTALL_SOURCE_DB_PASSWORD=source\n");
            EnvFile::applyWeb($path);

            self::assertSame('desk@example.test', getenv('STALL_MAIL_FROM'));
            self::assertFalse(getenv('STALL_SOURCE_DB_PASSWORD'));
        } finally {
            unlink($path);
            foreach ($before as $key => $value) {
                putenv($value === false ? $key : $key . '=' . $value);
            }
        }
    }

    public function testEveryKeyTheWebCodeNamesIsClassified(): void
    {
        $known = [...EnvScope::WEB, ...EnvScope::LOCAL_RESET, ...EnvScope::CLI_ONLY];
        $root = dirname(__DIR__, 3);
        $unclassified = [];
        foreach ([$root . '/src', $root . '/public'] as $directory) {
            $files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($directory));
            foreach ($files as $file) {
                if (!$file instanceof SplFileInfo || $file->getExtension() !== 'php') {
                    continue;
                }
                $source = (string) file_get_contents($file->getPathname());
                preg_match_all("/'((?:STALL|APP|PC)_[A-Z0-9_]+)'/", $source, $found);
                foreach ($found[1] as $key) {
                    if (!in_array($key, $known, true)) {
                        $unclassified[$key] = $file->getPathname();
                    }
                }
            }
        }

        self::assertSame([], $unclassified);
    }

    public function testNoKeyIsInTwoScopes(): void
    {
        $all = [...EnvScope::WEB, ...EnvScope::LOCAL_RESET, ...EnvScope::CLI_ONLY];

        self::assertSame(count($all), count(array_unique($all)));
    }
}
