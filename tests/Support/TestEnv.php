<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

/**
 * Runs a piece of a test with some environment variables changed, then puts
 * every one back as it was, even when the work throws.
 */
final class TestEnv
{
    /**
     * @template T
     * @param array<string, string|null> $vars null unsets the variable
     * @param callable(): T $work
     * @return T
     */
    public static function with(array $vars, callable $work): mixed
    {
        $previous = [];
        foreach ($vars as $name => $value) {
            $previous[$name] = getenv($name);
            putenv($value === null ? $name : $name . '=' . $value);
        }
        try {
            return $work();
        } finally {
            foreach ($previous as $name => $value) {
                putenv($value === false ? $name : $name . '=' . $value);
            }
        }
    }
}
