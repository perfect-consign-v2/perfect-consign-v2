<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared;

use PHPUnit\Framework\TestCase;
use RecursiveDirectoryIterator;
use RecursiveIteratorIterator;
use SplFileInfo;

/**
 * "stall" was the name of another project. The owner removed it on 2026-12-03
 * and does not want it back in any name: functions, roles, settings, methods
 * or script globals. Only the two one-time steps that rename an old host are
 * allowed to say it, and they go once the demo has deployed.
 */
final class NoStallNameTest extends TestCase
{
    private const ROOTS = ['src', 'bin', 'public', 'sql', 'tests', 'docs', '.github'];

    private const EXTENSIONS = ['php', 'sql', 'js', 'css', 'sh', 'ps1', 'yml', 'yaml', 'md', 'json'];

    /**
     * The one-time host renames, removed after the demo deploys, and the plan's
     * list of other projects' databases on the PC that must never be touched.
     */
    private const ALLOWED = [
        'bin/deploy-demo.sh',
        'bin/reinstall-empty-database.php',
        'docs/PLAN.md',
        'tests/Shared/NoStallNameTest.php',
    ];

    private const PATTERN = '/\bstall(?:\b|_)|\bstall[A-Z]|\bStall[A-Z_]|\bSTALL_/i';

    public function testNoFileNamesTheOldProject(): void
    {
        $root = dirname(__DIR__, 2);
        $found = [];
        foreach (self::ROOTS as $folder) {
            $path = $root . DIRECTORY_SEPARATOR . $folder;
            if (!is_dir($path)) {
                continue;
            }
            $files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($path, RecursiveDirectoryIterator::SKIP_DOTS));
            foreach ($files as $file) {
                if (!$file instanceof SplFileInfo || !in_array(strtolower($file->getExtension()), self::EXTENSIONS, true)) {
                    continue;
                }
                $relative = str_replace('\\', '/', substr($file->getPathname(), strlen($root) + 1));
                if (in_array($relative, self::ALLOWED, true)) {
                    continue;
                }
                $found = [...$found, ...$this->hits($relative, (string) file_get_contents($file->getPathname()))];
            }
        }

        self::assertSame([], $found, "these lines still name the old project:\n" . implode("\n", $found));
    }

    public function testThePatternCatchesEveryOldSpelling(): void
    {
        foreach (['stall_poster', 'STALL_DB_HOST', 'stallBackup()', 'window.stallCashOnly', 'StallDay', 'role stall', 'the stall prefix'] as $old) {
            self::assertSame(1, preg_match(self::PATTERN, $old), $old);
        }
        foreach (['install', 'reinstall-empty-database', 'testMissingOriginWithoutHostAllowThrows', 'Installer', 'pc2_poster'] as $fine) {
            self::assertSame(0, preg_match(self::PATTERN, $fine), $fine);
        }
    }

    /**
     * @return list<string>
     */
    private function hits(string $relative, string $text): array
    {
        $hits = [];
        foreach (preg_split('/\R/', $text) ?: [] as $index => $line) {
            if (preg_match(self::PATTERN, $line) === 1) {
                $hits[] = $relative . ':' . ($index + 1) . ': ' . trim($line);
            }
        }

        return $hits;
    }
}
