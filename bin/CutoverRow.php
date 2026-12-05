<?php

declare(strict_types=1);

/**
 * Reads one value of a PC1 row strictly. A value PC1 should always have and
 * does not, or one of the wrong shape, stops the load with the table, the row
 * and the column named: nothing is filled in.
 */
final class CutoverRow
{
    /**
     * @param array<array-key, mixed> $row
     */
    public static function text(array $row, string $column, string $what): string
    {
        $value = self::optionalText($row, $column);
        if ($value === null) {
            throw new RuntimeException($what . ' has no ' . $column);
        }

        return $value;
    }

    /**
     * Trimmed text, or null when PC1 holds nothing there.
     *
     * @param array<array-key, mixed> $row
     */
    public static function optionalText(array $row, string $column): ?string
    {
        $value = $row[$column] ?? null;
        if ($value === null) {
            return null;
        }
        if (!is_string($value) && !is_int($value)) {
            throw new RuntimeException('PC1 ' . $column . ' is not text');
        }
        $value = trim((string) $value);

        return $value === '' ? null : $value;
    }

    /**
     * PC1 money (dollars with two decimals, e.g. 22.50) in cents. JSON gives
     * it as a number; it must be a whole number of cents.
     *
     * @param array<array-key, mixed> $row
     */
    public static function cents(array $row, string $column, string $what): int
    {
        return self::scaled($row, $column, $what, 100);
    }

    /**
     * A PC1 percent (e.g. 10.00) in basis points (1000).
     *
     * @param array<array-key, mixed> $row
     */
    public static function bps(array $row, string $column, string $what): int
    {
        return self::scaled($row, $column, $what, 100);
    }

    /**
     * A PC1 whole number (already cents, a count).
     *
     * @param array<array-key, mixed> $row
     */
    public static function integer(array $row, string $column, string $what): int
    {
        $value = $row[$column] ?? null;
        if (!is_int($value)) {
            throw new RuntimeException($what . ' has no whole ' . $column);
        }

        return $value;
    }

    /**
     * @param array<array-key, mixed> $row
     */
    public static function flag(array $row, string $column, string $what): bool
    {
        $value = $row[$column] ?? null;
        if (!is_bool($value)) {
            throw new RuntimeException($what . ' has no ' . $column);
        }

        return $value;
    }

    /**
     * A PC1 moment (timestamptz), or null.
     *
     * @param array<array-key, mixed> $row
     */
    public static function moment(array $row, string $column): ?DateTimeImmutable
    {
        $value = self::optionalText($row, $column);
        if ($value === null) {
            return null;
        }
        $moment = DateTimeImmutable::createFromFormat('Y-m-d\TH:i:sP', $value)
            ?: DateTimeImmutable::createFromFormat('Y-m-d\TH:i:s.uP', $value);
        if ($moment === false) {
            throw new RuntimeException('PC1 ' . $column . ' is not a moment: ' . $value);
        }

        return $moment;
    }

    /**
     * The store's calendar day of a PC1 moment.
     */
    public static function day(DateTimeImmutable $moment, string $timeZone): string
    {
        return $moment->setTimezone(new DateTimeZone($timeZone))->format('Y-m-d');
    }

    /**
     * A PC1 date column (YYYY-MM-DD), or null.
     *
     * @param array<array-key, mixed> $row
     */
    public static function date(array $row, string $column): ?string
    {
        $value = self::optionalText($row, $column);
        if ($value === null) {
            return null;
        }
        if (preg_match('/^\d{4}-\d{2}-\d{2}$/', $value) !== 1) {
            throw new RuntimeException('PC1 ' . $column . ' is not a date: ' . $value);
        }

        return $value;
    }

    /**
     * @param array<array-key, mixed> $row
     */
    private static function scaled(array $row, string $column, string $what, int $scale): int
    {
        $value = $row[$column] ?? null;
        if (!is_int($value) && !is_float($value)) {
            throw new RuntimeException($what . ' has no ' . $column);
        }
        $scaled = round($value * $scale);
        if (abs($value * $scale - $scaled) > 0.000001) {
            throw new RuntimeException($what . ' has a ' . $column . ' finer than ' . (1 / $scale) . ': ' . $value);
        }

        return (int) $scaled;
    }
}
