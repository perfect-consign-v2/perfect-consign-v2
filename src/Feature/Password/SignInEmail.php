<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Shared\Tenant\TenantRecord;
use PDO;

/**
 * Writes a confirmed sign-in email. The credentials version moves with it,
 * so every browser signed in under the old address signs in again, and the
 * email update ends open password-reset links (platform.expire_password_resets).
 * Owners live in platform.owners (web role); staff in the mall's own table
 * (mall role).
 */
final class SignInEmail
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly DatabaseRole $roles,
    ) {
    }

    public function store(TenantRecord $tenant, string $kind, string $accountId, string $email): void
    {
        if ($kind === 'owner') {
            $this->roles->reset();
            try {
                $this->write(
                    'UPDATE platform.owners
                     SET email = ?, credentials_version = credentials_version + 1
                     WHERE id = ?::uuid AND tenant_id = ?::uuid',
                    [$email, $accountId, $tenant->id],
                );
            } finally {
                $this->roles->assume($tenant->role);
            }

            return;
        }
        $this->roles->assume($tenant->role);
        $this->write(
            'UPDATE ' . $this->table($tenant->schema) . '
             SET email = ?, credentials_version = credentials_version + 1
             WHERE id = ?::uuid',
            [$email, $accountId],
        );
    }

    /**
     * @param list<string> $params
     */
    private function write(string $sql, array $params): void
    {
        $statement = $this->pdo->prepare($sql);
        try {
            $statement->execute($params);
        } catch (\PDOException $error) {
            if (($error->errorInfo[0] ?? '') === '23505') {
                throw new \InvalidArgumentException('That email is already used on another sign-in.');
            }

            throw $error;
        }
        if ($statement->rowCount() !== 1) {
            throw new \InvalidArgumentException('That sign-in was not found.');
        }
    }

    private function table(string $schema): string
    {
        if (preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1) {
            throw new \RuntimeException('the mall schema is not usable');
        }

        return $schema . '.staff';
    }
}
