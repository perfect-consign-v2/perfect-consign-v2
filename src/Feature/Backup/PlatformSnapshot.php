<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Backup;

use PDO;

/**
 * The platform rows that go with one mall's schema dump: the tenant row and every owner row.
 *
 * @phpstan-type OwnerRow array{
 *     id: string,
 *     username: string,
 *     password_hash: string,
 *     created_at: string,
 *     email: ?string,
 *     credentials_version: int,
 *     can_sign_in: bool,
 *     email_verified_at: ?string
 * }
 * @phpstan-type TenantRow array{id: string, slug: string, schema: string, display_name: string, created_at: string}
 */
final class PlatformSnapshot
{
    /**
     * The password an owner restored from an owner download has. It is not a password_hash()
     * result, so password_verify() refuses every password until Forgot password sets one.
     */
    public const LOCKED_PASSWORD = '!';

    /**
     * @return TenantRow
     */
    public function tenant(PDO $pdo, string $slug): array
    {
        $statement = $pdo->prepare(
            'SELECT id, slug, schema_name, display_name, created_at FROM platform.tenants WHERE slug = ?'
        );
        $statement->execute([$slug]);
        $row = $statement->fetch(PDO::FETCH_ASSOC);
        $tenant = $this->tenantRow($row, $slug);
        if ($tenant === null) {
            throw new BackupException('That mall has no backup.');
        }

        return $tenant;
    }

    /**
     * @return list<OwnerRow>
     */
    public function owners(PDO $pdo, string $tenantId): array
    {
        $statement = $pdo->prepare(
            'SELECT id::text AS id, username, password_hash, created_at::text AS created_at, email,
                    credentials_version, can_sign_in, email_verified_at::text AS email_verified_at
             FROM platform.owners
             WHERE tenant_id = ?::uuid
             ORDER BY lower(username)'
        );
        $statement->execute([$tenantId]);
        $owners = [];
        while ($row = $statement->fetch(PDO::FETCH_ASSOC)) {
            $owners[] = $this->ownerRow($row);
        }

        return $owners;
    }

    /**
     * @param TenantRow $tenant
     * @param list<OwnerRow> $owners
     */
    public function platformSql(PDO $pdo, array $tenant, array $owners, OwnerSecrets $secrets): string
    {
        $sql = 'INSERT INTO platform.tenants (id, slug, schema_name, display_name, created_at) VALUES ('
            . $this->quote($pdo, $tenant['id']) . ', '
            . $this->quote($pdo, $tenant['slug']) . ', '
            . $this->quote($pdo, $tenant['schema']) . ', '
            . $this->quote($pdo, $tenant['display_name']) . ', '
            . $this->quote($pdo, $tenant['created_at'])
            . ");\n";
        foreach ($owners as $owner) {
            $sql .= $this->ownerSql($pdo, $tenant['id'], self::released($owner, $secrets));
        }

        return $sql;
    }

    /**
     * @param TenantRow $tenant
     * @param list<OwnerRow> $owners
     */
    public function manifest(
        string $backupId,
        string $takenAt,
        array $tenant,
        array $owners,
        string $version,
        string $schemaHash,
        OwnerSecrets $secrets,
    ): string {
        $text = 'backup_id=' . $backupId . "\n"
            . 'taken_at=' . $takenAt . "\n"
            . 'tenant_id=' . $tenant['id'] . "\n"
            . 'slug=' . $tenant['slug'] . "\n"
            . 'schema=' . $tenant['schema'] . "\n"
            . 'postgres=' . $version . "\n"
            . 'schema_sha256=' . $schemaHash . "\n"
            . 'owner_secrets=' . $secrets->value . "\n"
            . 'owner_count=' . (string) count($owners) . "\n";
        foreach ($owners as $index => $owner) {
            $prefix = 'owner.' . (string) $index . '.';
            $text .= $prefix . 'id=' . $owner['id'] . "\n"
                . $prefix . 'username=' . $owner['username'] . "\n"
                . $prefix . 'email=' . ($owner['email'] ?? '') . "\n"
                . $prefix . 'credentials_version=' . (string) $owner['credentials_version'] . "\n"
                . $prefix . 'can_sign_in=' . ($owner['can_sign_in'] ? 'true' : 'false') . "\n"
                . $prefix . 'email_verified_at=' . ($owner['email_verified_at'] ?? '') . "\n"
                . $prefix . 'created_at=' . $owner['created_at'] . "\n";
            if ($secrets === OwnerSecrets::Kept) {
                $text .= $prefix . 'password_hash=' . $owner['password_hash'] . "\n";
            }
        }

        return $text;
    }

    /**
     * The owner row as a backup with these secrets may carry it. A withheld row keeps everything
     * but the password: the hash is locked and the credentials version moves on, so no session
     * from before the backup is honoured after a restore either.
     *
     * @param OwnerRow $owner
     * @return OwnerRow
     */
    public static function released(array $owner, OwnerSecrets $secrets): array
    {
        if ($secrets === OwnerSecrets::Kept) {
            return $owner;
        }
        $owner['password_hash'] = self::LOCKED_PASSWORD;
        $owner['credentials_version']++;

        return $owner;
    }

    /**
     * @param OwnerRow $owner
     */
    private function ownerSql(PDO $pdo, string $tenantId, array $owner): string
    {
        return 'INSERT INTO platform.owners (id, tenant_id, username, password_hash, created_at, email,'
            . ' credentials_version, can_sign_in, email_verified_at) VALUES ('
            . $this->quote($pdo, $owner['id']) . ', '
            . $this->quote($pdo, $tenantId) . ', '
            . $this->quote($pdo, $owner['username']) . ', '
            . $this->quote($pdo, $owner['password_hash']) . ', '
            . $this->quote($pdo, $owner['created_at']) . ', '
            . $this->optional($pdo, $owner['email']) . ', '
            . (string) $owner['credentials_version'] . ', '
            . ($owner['can_sign_in'] ? 'true' : 'false') . ', '
            . $this->optional($pdo, $owner['email_verified_at'])
            . ");\n";
    }

    /**
     * @return TenantRow|null
     */
    private function tenantRow(mixed $row, string $slug): ?array
    {
        if (!is_array($row)) {
            return null;
        }
        $id = $row['id'] ?? null;
        $schema = $row['schema_name'] ?? null;
        $displayName = $row['display_name'] ?? null;
        $createdAt = $row['created_at'] ?? null;
        if (!is_string($id) || !is_string($schema) || !is_string($displayName) || !is_string($createdAt)) {
            return null;
        }
        if (preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1) {
            return null;
        }

        return [
            'id' => $id,
            'slug' => $slug,
            'schema' => $schema,
            'display_name' => $displayName,
            'created_at' => $createdAt,
        ];
    }

    /**
     * @return OwnerRow
     */
    private function ownerRow(mixed $row): array
    {
        if (!is_array($row)) {
            throw new BackupException('The backup could not be taken.');
        }
        $owner = OwnerRows::row(
            $row['id'] ?? null,
            $row['username'] ?? null,
            $row['password_hash'] ?? null,
            $row['created_at'] ?? null,
            $row['email'] ?? null,
            $row['credentials_version'] ?? null,
            $row['can_sign_in'] ?? null,
            $row['email_verified_at'] ?? null,
        );
        if ($owner === null) {
            throw new BackupException('The backup could not be taken.');
        }

        return $owner;
    }

    private function optional(PDO $pdo, ?string $value): string
    {
        return $value === null ? 'NULL' : $this->quote($pdo, $value);
    }

    private function quote(PDO $pdo, string $value): string
    {
        $quoted = $pdo->quote($value);
        if ($quoted === false) {
            throw new BackupException('The backup could not be taken.');
        }

        return $quoted;
    }
}
