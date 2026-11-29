<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Log;

use PerfectApp\Logger\FileLogger;
use RuntimeException;

/**
 * The one way the site and the command scripts open var/log. The directory is 0700 and each log
 * file is 0600 before the first line is appended, so a log never inherits a looser process umask
 * and an existing directory or file left looser by an older script is tightened.
 */
final class PrivateLog
{
    public const DIRECTORY_MODE = 0700;

    public const FILE_MODE = 0600;

    public static function directory(string $root): string
    {
        $directory = $root . DIRECTORY_SEPARATOR . 'var' . DIRECTORY_SEPARATOR . 'log';
        self::ensureDirectory($directory);

        return $directory;
    }

    public static function logger(string $root, string $file): FileLogger
    {
        if (preg_match('/^[a-z][a-z0-9-]*\.log$/', $file) !== 1) {
            throw new RuntimeException('the log file name is not a log file name');
        }
        $path = self::directory($root) . DIRECTORY_SEPARATOR . $file;
        self::ensureFile($path);

        return new FileLogger($path);
    }

    public static function ensureDirectory(string $directory): void
    {
        if (!is_dir($directory) && !mkdir($directory, self::DIRECTORY_MODE, true) && !is_dir($directory)) {
            throw new RuntimeException('the log directory could not be created');
        }
        self::tighten($directory, self::DIRECTORY_MODE, 'the log directory could not be made private');
    }

    public static function ensureFile(string $path): void
    {
        if (!is_file($path)) {
            $previous = umask(0077);
            try {
                $handle = fopen($path, 'ab');
            } finally {
                umask($previous);
            }
            if ($handle === false) {
                throw new RuntimeException('the log file could not be created');
            }
            fclose($handle);
        }
        self::tighten($path, self::FILE_MODE, 'the log file could not be made private');
    }

    private static function tighten(string $path, int $mode, string $refusal): void
    {
        clearstatcache(true, $path);
        $current = fileperms($path);
        if ($current !== false && ($current & 0777) === $mode) {
            return;
        }
        if (!chmod($path, $mode)) {
            throw new RuntimeException($refusal);
        }
    }
}
