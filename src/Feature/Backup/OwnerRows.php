<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Backup;

/**
 * Reads owner rows from the database or from a backup manifest, and refuses anything that is not
 * a whole owner row. A manifest line is `key=value`, so no field may hold a line break.
 *
 * @phpstan-import-type OwnerRow from PlatformSnapshot
 */
final class OwnerRows
{
    /**
     * @return OwnerRow|null
     */
    public static function row(
        mixed $id,
        mixed $username,
        mixed $passwordHash,
        mixed $createdAt,
        mixed $email,
        mixed $credentialsVersion,
        mixed $canSignIn,
        mixed $emailVerifiedAt,
    ): ?array {
        $version = self::version($credentialsVersion);
        $signIn = self::flag($canSignIn);
        $email = self::optional($email);
        $emailVerifiedAt = self::optional($emailVerifiedAt);
        if (
            !self::matches($id, '/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/')
            || !self::matches($username, '/^[a-z][a-z0-9-]{0,62}$/')
            || !self::text($passwordHash) || !self::text($createdAt)
            || $version === null || $signIn === null || $email === false || $emailVerifiedAt === false
        ) {
            return null;
        }

        return [
            'id' => $id,
            'username' => $username,
            'password_hash' => $passwordHash,
            'created_at' => $createdAt,
            'email' => $email,
            'credentials_version' => $version,
            'can_sign_in' => $signIn,
            'email_verified_at' => $emailVerifiedAt,
        ];
    }

    /**
     * Every owner a platform copy's manifest lists, or a refusal. An owner download withholds the
     * password hashes, so it cannot restore sign-ins and is refused here.
     *
     * @param array<string, string> $fields
     * @return list<OwnerRow>
     */
    public static function fromManifest(array $fields): array
    {
        if (($fields['owner_secrets'] ?? '') !== OwnerSecrets::Kept->value) {
            throw new BackupException('this backup does not carry the owner sign-ins');
        }
        $count = $fields['owner_count'] ?? '';
        if (preg_match('/^(0|[1-9][0-9]{0,3})$/', $count) !== 1) {
            throw new BackupException('the backup does not say how many owners it has');
        }
        $owners = [];
        for ($index = 0; $index < (int) $count; $index++) {
            $prefix = 'owner.' . (string) $index . '.';
            $owner = self::row(
                $fields[$prefix . 'id'] ?? null,
                $fields[$prefix . 'username'] ?? null,
                $fields[$prefix . 'password_hash'] ?? null,
                $fields[$prefix . 'created_at'] ?? null,
                $fields[$prefix . 'email'] ?? null,
                $fields[$prefix . 'credentials_version'] ?? null,
                $fields[$prefix . 'can_sign_in'] ?? null,
                $fields[$prefix . 'email_verified_at'] ?? null,
            );
            if ($owner === null) {
                throw new BackupException('owner ' . (string) $index . ' in the backup is not a whole owner');
            }
            $owners[] = $owner;
        }

        return $owners;
    }

    /**
     * @phpstan-assert-if-true string $value
     */
    private static function matches(mixed $value, string $pattern): bool
    {
        return is_string($value) && preg_match($pattern, $value) === 1;
    }

    /**
     * @phpstan-assert-if-true string $value
     */
    private static function text(mixed $value): bool
    {
        return is_string($value) && self::line($value);
    }

    private static function line(string $value): bool
    {
        return $value !== '' && !str_contains($value, "\n") && !str_contains($value, "\r");
    }

    /**
     * A column that may be NULL. The manifest writes NULL as an empty value.
     */
    private static function optional(mixed $value): string|false|null
    {
        if ($value === null || $value === '') {
            return null;
        }

        return is_string($value) && self::line($value) ? $value : false;
    }

    private static function version(mixed $value): ?int
    {
        if (is_string($value) && preg_match('/^[1-9][0-9]{0,8}$/', $value) === 1) {
            return (int) $value;
        }
        if (is_int($value) && $value >= 1) {
            return $value;
        }

        return null;
    }

    private static function flag(mixed $value): ?bool
    {
        return match ($value) {
            true, 'true', 't' => true,
            false, 'false', 'f' => false,
            default => null,
        };
    }
}
