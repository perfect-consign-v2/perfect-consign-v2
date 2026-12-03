<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Signup;

use PDOException;
use RuntimeException;

/**
 * The store name, owner email, time zone, and password a signup asks for,
 * checked the same way for the public form and for an operator. Whether a time
 * zone is one a store may choose is the database's rule (platform.store_time_zones).
 */
final class SignupInput
{
    /**
     * @return array{0: string, 1: string, 2: string}
     */
    public static function checked(
        string $storeName,
        string $email,
        string $timeZone,
        #[\SensitiveParameter] string $password,
        #[\SensitiveParameter] string $confirm,
    ): array {
        $storeName = trim($storeName);
        $email = strtolower(trim($email));
        if ($storeName === '' || strlen($storeName) > 120) {
            throw new RuntimeException('Enter a store name.');
        }
        if (preg_match('/^[^@\s]+@[^@\s]+\.[^@\s]+$/', $email) !== 1 || strlen($email) > 200) {
            throw new RuntimeException('Enter a valid email address.');
        }
        if ($timeZone === '') {
            throw new RuntimeException('Choose the store\'s time zone.');
        }
        if (strlen($password) < 8) {
            throw new RuntimeException('Password must be at least 8 characters.');
        }
        if ($password !== $confirm) {
            throw new RuntimeException('Password confirmation does not match.');
        }

        return [$storeName, $email, $timeZone];
    }

    /**
     * The database's own sentence for a refused signup (one that starts with a
     * capital and ends with a period), or the fallback.
     */
    public static function refusal(PDOException $error, string $fallback): string
    {
        $state = (string) $error->getCode();
        if (!in_array($state, ['22023', '23505', '23514'], true)) {
            return $fallback;
        }
        $message = $error->errorInfo[2] ?? '';
        if (!is_string($message) || preg_match('/ERROR:\s+([A-Z][^\n]*\.)/', $message, $match) !== 1) {
            return $fallback;
        }

        return $match[1];
    }
}
