<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

/**
 * Text a request carries, made safe for a Postgres `text` column, which
 * refuses invalid UTF-8 and NUL. Data the app acts on (path, query, form
 * fields, upload names) is refused whole when it is not clean: guessing what a
 * mangled field meant is not safe. Trace headers (User-Agent, Referer, Accept,
 * Host, the logged target) are only recorded, so they are cleaned instead:
 * control bytes dropped, cut to a byte limit without splitting a character,
 * and every byte that is not part of a valid UTF-8 sequence replaced by `?`.
 */
final class RequestText
{
    private const VALID_SEQUENCE = '[\x00-\x7F]'
        . '|[\xC2-\xDF][\x80-\xBF]'
        . '|\xE0[\xA0-\xBF][\x80-\xBF]'
        . '|[\xE1-\xEC\xEE\xEF][\x80-\xBF]{2}'
        . '|\xED[\x80-\x9F][\x80-\xBF]'
        . '|\xF0[\x90-\xBF][\x80-\xBF]{2}'
        . '|[\xF1-\xF3][\x80-\xBF]{3}'
        . '|\xF4[\x80-\x8F][\x80-\xBF]{2}';

    public static function readable(string $text): bool
    {
        return !str_contains($text, "\0") && preg_match('//u', $text) === 1;
    }

    /**
     * Refuses the request unless every key and string value in $values,
     * at any depth, is readable text.
     *
     * @param array<mixed> $values
     */
    public static function assertReadable(array $values, string $where): void
    {
        foreach ($values as $key => $value) {
            if (is_string($key) && !self::readable($key)) {
                throw new RequestRefused('the ' . $where . ' is not UTF-8 text');
            }
            if (is_array($value)) {
                self::assertReadable($value, $where);

                continue;
            }
            if (is_string($value) && !self::readable($value)) {
                throw new RequestRefused('the ' . $where . ' is not UTF-8 text');
            }
        }
    }

    public static function trace(mixed $value, int $max): string
    {
        if (!is_string($value) || $value === '') {
            return '';
        }
        $clean = preg_replace('/[\x00-\x1F\x7F]/', '', $value);
        if (!is_string($clean) || $clean === '') {
            return '';
        }
        if (strlen($clean) > $max) {
            $clean = substr($clean, 0, $max);
        }

        return self::scrub($clean);
    }

    private static function scrub(string $text): string
    {
        if (preg_match('//u', $text) === 1) {
            return $text;
        }
        $scrubbed = preg_replace('/(?:' . self::VALID_SEQUENCE . ')(*SKIP)(*FAIL)|[\x80-\xFF]/', '?', $text);
        if (!is_string($scrubbed)) {
            throw new \RuntimeException('a request header could not be cleaned');
        }

        return $scrubbed;
    }
}
