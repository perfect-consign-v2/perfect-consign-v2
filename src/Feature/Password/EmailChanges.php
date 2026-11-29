<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

use PerfectConsign\Shared\Tenant\TenantRecord;
use PDO;

/**
 * Open requests to move a sign-in to a new email (platform.email_changes).
 * Only a SHA-256 of the link token is stored; a request lasts 30 minutes,
 * a newer request for the same account ends the older one, and a link is
 * spent once. The caller runs these as the web role, with the mall role set
 * aside.
 */
final class EmailChanges
{
    public const EXPIRED = 'This link has expired or was already used. Ask for the change again.';

    public function __construct(private readonly PDO $pdo)
    {
    }

    public function issue(TenantRecord $tenant, string $kind, string $accountId, string $email): string
    {
        $raw = rtrim(strtr(base64_encode(random_bytes(32)), '+/', '-_'), '=');
        $this->pdo->beginTransaction();
        try {
            $this->expire($tenant, $kind, $accountId);
            $statement = $this->pdo->prepare(
                'INSERT INTO platform.email_changes
                     (tenant_id, account_kind, account_id, new_email, token_hash, expires_at)
                 VALUES (?::uuid, ?, ?::uuid, ?, ?, clock_timestamp() + interval \'30 minutes\')'
            );
            $statement->execute([$tenant->id, $kind, $accountId, $email, hash('sha256', $raw)]);
            $this->pdo->commit();
        } catch (\Throwable $error) {
            if ($this->pdo->inTransaction()) {
                $this->pdo->rollBack();
            }
            throw $error;
        }

        return $raw;
    }

    /**
     * The new address an open link for this account would set, or null.
     */
    public function pending(TenantRecord $tenant, string $kind, string $accountId, #[\SensitiveParameter] string $token): ?string
    {
        $row = $this->row($tenant, $kind, $accountId, $token, false);

        return $row === null ? null : $row['email'];
    }

    /**
     * Locks an open link for this account inside the caller's transaction.
     *
     * @return array{id: string, email: string}|null
     */
    public function lock(TenantRecord $tenant, string $kind, string $accountId, #[\SensitiveParameter] string $token): ?array
    {
        return $this->row($tenant, $kind, $accountId, $token, true);
    }

    public function consume(string $id): void
    {
        $statement = $this->pdo->prepare(
            'UPDATE platform.email_changes
             SET used_at = clock_timestamp()
             WHERE id = ?::uuid AND used_at IS NULL'
        );
        $statement->execute([$id]);
        if ($statement->rowCount() !== 1) {
            throw new \InvalidArgumentException(self::EXPIRED);
        }
    }

    /**
     * @return array{id: string, email: string}|null
     */
    private function row(TenantRecord $tenant, string $kind, string $accountId, #[\SensitiveParameter] string $token, bool $lock): ?array
    {
        if (preg_match('/^[A-Za-z0-9_-]{43}$/', $token) !== 1) {
            return null;
        }
        $statement = $this->pdo->prepare(
            'SELECT id::text AS id, new_email
             FROM platform.email_changes
             WHERE tenant_id = ?::uuid
               AND account_kind = ?
               AND account_id = ?::uuid
               AND token_hash = ?
               AND used_at IS NULL
               AND expires_at > clock_timestamp()'
            . ($lock ? ' FOR UPDATE' : '')
        );
        $statement->execute([$tenant->id, $kind, $accountId, hash('sha256', $token)]);
        $row = $statement->fetch();
        if (!is_array($row) || !is_string($row['id'] ?? null) || !is_string($row['new_email'] ?? null)) {
            return null;
        }

        return ['id' => $row['id'], 'email' => $row['new_email']];
    }

    private function expire(TenantRecord $tenant, string $kind, string $accountId): void
    {
        $statement = $this->pdo->prepare(
            'UPDATE platform.email_changes
             SET used_at = clock_timestamp()
             WHERE tenant_id = ?::uuid
               AND account_kind = ?
               AND account_id = ?::uuid
               AND used_at IS NULL'
        );
        $statement->execute([$tenant->id, $kind, $accountId]);
    }
}
