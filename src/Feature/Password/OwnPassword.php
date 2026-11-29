<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Shared\Tenant\TenantRecord;
use PDO;

/**
 * A signed-in owner or staff member changing their own password, and the
 * current-password check an email change asks for (EmailChangeRequest).
 * The current password is checked by CurrentPasswordCheck as a sign-in to
 * that store account, so a wrong one counts against the same
 * limits as the door at `/`. confirm*() runs before the change, in its own
 * transaction: a wrong password must stay counted when the change is refused.
 */
final class OwnPassword
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly DatabaseRole $roles,
        private readonly PasswordChoice $passwords,
        private readonly CurrentPasswordCheck $check,
    ) {
    }

    public function confirmOwner(
        TenantRecord $tenant,
        string $accountId,
        string $username,
        #[\SensitiveParameter] string $current,
    ): void {
        $this->confirm($tenant, $username, $current, $this->ownerHash($tenant, $accountId));
    }

    public function confirmStaff(
        TenantRecord $tenant,
        string $accountId,
        string $username,
        #[\SensitiveParameter] string $current,
    ): void {
        $this->confirm($tenant, $username, $current, $this->staffHash($tenant->schema, $accountId));
    }

    /**
     * After confirmOwner(): saves the new password.
     */
    public function changeOwner(
        TenantRecord $tenant,
        string $accountId,
        #[\SensitiveParameter] string $next,
        #[\SensitiveParameter] string $confirm,
    ): string {
        $hash = $this->passwords->replacement($this->ownerHash($tenant, $accountId), $next, $confirm);
        $this->roles->reset();
        try {
            return $this->writeOwner($tenant->id, $accountId, $hash);
        } finally {
            $this->roles->assume($tenant->role);
        }
    }

    /**
     * After confirmStaff(): saves the new password.
     */
    public function changeStaff(
        TenantRecord $tenant,
        string $accountId,
        #[\SensitiveParameter] string $next,
        #[\SensitiveParameter] string $confirm,
    ): string {
        $hash = $this->passwords->replacement($this->staffHash($tenant->schema, $accountId), $next, $confirm);

        return $this->writeStaff($tenant->schema, $accountId, $hash);
    }

    /**
     * The gate's functions belong to the web role, so the check runs with
     * the mall role set aside and the hash already read.
     */
    private function confirm(
        TenantRecord $tenant,
        string $username,
        #[\SensitiveParameter] string $current,
        #[\SensitiveParameter] string $hash,
    ): void {
        $this->roles->reset();
        try {
            $this->check->confirm($tenant->id, $username, $current, $hash);
        } finally {
            $this->roles->assume($tenant->role);
        }
    }

    private function writeOwner(string $tenantId, string $accountId, #[\SensitiveParameter] string $hash): string
    {
        $statement = $this->pdo->prepare(
            'UPDATE platform.owners
             SET password_hash = ?, credentials_version = credentials_version + 1
             WHERE id = ?::uuid AND tenant_id = ?::uuid
             RETURNING credentials_version'
        );
        $statement->execute([$hash, $accountId, $tenantId]);

        return $this->version($statement->fetchColumn());
    }

    private function writeStaff(string $schema, string $accountId, #[\SensitiveParameter] string $hash): string
    {
        $statement = $this->pdo->prepare(
            'UPDATE ' . $this->table($schema) . '
             SET password_hash = ?, credentials_version = credentials_version + 1
             WHERE id = ?::uuid
             RETURNING credentials_version'
        );
        $statement->execute([$hash, $accountId]);

        return $this->version($statement->fetchColumn());
    }

    private function ownerHash(TenantRecord $tenant, string $accountId): string
    {
        $this->roles->reset();
        try {
            $statement = $this->pdo->prepare(
                'SELECT password_hash FROM platform.owners WHERE id = ?::uuid AND tenant_id = ?::uuid'
            );
            $statement->execute([$accountId, $tenant->id]);

            return $this->hash($statement->fetchColumn());
        } finally {
            $this->roles->assume($tenant->role);
        }
    }

    private function staffHash(string $schema, string $accountId): string
    {
        $statement = $this->pdo->prepare(
            'SELECT password_hash FROM ' . $this->table($schema) . ' WHERE id = ?::uuid'
        );
        $statement->execute([$accountId]);

        return $this->hash($statement->fetchColumn());
    }

    private function hash(mixed $value): string
    {
        if (!is_string($value) || $value === '') {
            throw new \InvalidArgumentException('That sign-in was not found.');
        }

        return $value;
    }

    private function version(mixed $value): string
    {
        if (is_int($value)) {
            $value = (string) $value;
        }
        if (!is_string($value) || ctype_digit($value) !== true) {
            throw new \InvalidArgumentException('That sign-in was not found.');
        }

        return $value;
    }

    private function table(string $schema): string
    {
        if (preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1) {
            throw new \RuntimeException('the mall schema is not usable');
        }

        return $schema . '.staff';
    }
}
