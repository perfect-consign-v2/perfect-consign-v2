<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Backup;

/**
 * Reads the `key=value` manifest.txt that PlatformSnapshot::manifest() writes.
 */
final class BackupManifest
{
    /**
     * @return array<string, string>
     */
    public static function read(string $path): array
    {
        $text = is_file($path) ? file_get_contents($path) : false;
        if ($text === false) {
            throw new BackupException('The backup could not be read.');
        }

        return self::fields($text);
    }

    /**
     * @return array<string, string>
     */
    public static function fields(string $text): array
    {
        $fields = [];
        foreach (explode("\n", str_replace("\r\n", "\n", $text)) as $line) {
            if ($line === '') {
                continue;
            }
            $parts = explode('=', $line, 2);
            if (count($parts) !== 2 || preg_match('/^[a-z0-9_.]+$/', $parts[0]) !== 1 || array_key_exists($parts[0], $fields)) {
                throw new BackupException('The backup manifest is not a manifest.');
            }
            $fields[$parts[0]] = $parts[1];
        }

        return $fields;
    }
}
