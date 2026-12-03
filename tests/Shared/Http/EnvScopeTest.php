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
    private const FILE = "APP_ENV=production\nPC2_APP_PASSWORD=web\nPC2_DB_USER=pc2\n"
        . "PC2_DB_PASSWORD=owner\nPC2_WORKER_PASSWORD=worker\nPC2_PLATFORM_ADMIN_PASSWORD=plant\n"
        . "PC2_OWNER_PASSWORD=demo\nPC2_SOURCE_DB_PASSWORD=source\nPC2_ALLOW_TENANT_RESET=1\n";

    /** @var array<string, string|false> */
    private array $saved = [];

    protected function setUp(): void
    {
        foreach (['APP_ENV', 'PC2_ALLOW_TENANT_RESET'] as $key) {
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

        self::assertSame(['APP_ENV', 'PC2_APP_PASSWORD', 'PC2_ALLOW_TENANT_RESET'], array_keys($kept));
    }

    public function testLocalResetAddsTheLocalOwnerLoginAndNothingElse(): void
    {
        $kept = EnvScope::web(EnvFile::parse(str_replace('APP_ENV=production', 'APP_ENV=local', self::FILE)));

        self::assertSame('pc2', $kept['PC2_DB_USER'] ?? null);
        self::assertSame('owner', $kept['PC2_DB_PASSWORD'] ?? null);
        self::assertSame('demo', $kept['PC2_OWNER_PASSWORD'] ?? null);
        self::assertArrayNotHasKey('PC2_WORKER_PASSWORD', $kept);
        self::assertArrayNotHasKey('PC2_PLATFORM_ADMIN_PASSWORD', $kept);
        self::assertArrayNotHasKey('PC2_SOURCE_DB_PASSWORD', $kept);
    }

    public function testTheProcessEnvironmentDecidesBeforeTheFile(): void
    {
        putenv('APP_ENV=production');
        $kept = EnvScope::web(EnvFile::parse(str_replace('APP_ENV=production', 'APP_ENV=local', self::FILE)));

        self::assertArrayNotHasKey('PC2_DB_PASSWORD', $kept);
    }

    public function testApplyWebLoadsOnlyWebKeys(): void
    {
        $keys = ['PC2_MAIL_FROM', 'PC2_SOURCE_DB_PASSWORD'];
        $before = [];
        foreach ($keys as $key) {
            $before[$key] = getenv($key);
            putenv($key);
        }
        $path = tempnam(sys_get_temp_dir(), 'env');
        self::assertIsString($path);
        try {
            file_put_contents($path, "PC2_MAIL_FROM=desk@example.test\nPC2_SOURCE_DB_PASSWORD=source\n");
            EnvFile::applyWeb($path);

            self::assertSame('desk@example.test', getenv('PC2_MAIL_FROM'));
            self::assertFalse(getenv('PC2_SOURCE_DB_PASSWORD'));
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
                preg_match_all("/'((?:PC2|APP|PC)_[A-Z0-9_]+)'/", $source, $found);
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
