<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Bootstrap\SignInDirectory;
use PerfectConsign\Shared\Tenant\TenantRecord;

/**
 * Moving a sign-in to a new email takes two steps. Asking needs the current
 * password (counted like a sign-in) and mails a 30-minute link to the new
 * address, plus a notice to the old one. Confirming needs the same account
 * signed in and that link; only then does the address change. A mistyped
 * address or a borrowed browser can no longer move the sign-in somewhere
 * its owner cannot reach.
 */
final class EmailChangeRequest
{
    public function __construct(
        private readonly DatabaseRole $roles,
        private readonly OwnPassword $passwords,
        private readonly RecoveryAddress $addresses,
        private readonly SignInDirectory $directory,
        private readonly EmailChanges $changes,
        private readonly EmailChangeLetter $letters,
        private readonly SignInEmail $emails,
    ) {
    }

    /**
     * @param array{kind: string, id: string, username: string, email: string} $account
     */
    public function ask(
        TenantRecord $tenant,
        array $account,
        #[\SensitiveParameter] string $current,
        string $email,
        string $origin,
    ): string {
        $email = $this->addresses->parse($email);
        if ($account['kind'] === 'owner') {
            $this->passwords->confirmOwner($tenant, $account['id'], $account['username'], $current);
        } else {
            $this->passwords->confirmStaff($tenant, $account['id'], $account['username'], $current);
        }
        if (strtolower($email) === strtolower($account['email'])) {
            throw new \InvalidArgumentException('That is already your sign-in email.');
        }
        $this->refuseTaken($tenant, $email);
        if (!$this->letters->ready($tenant)) {
            throw new \InvalidArgumentException(EmailChangeLetter::NO_MAIL);
        }
        $this->roles->reset();
        try {
            $token = $this->changes->issue($tenant, $account['kind'], $account['id'], $email);
        } finally {
            $this->roles->assume($tenant->role);
        }
        $this->letters->send($tenant, $account['username'], $account['email'], $email, $origin, $token);

        return $email;
    }

    public function pending(TenantRecord $tenant, string $kind, string $accountId, #[\SensitiveParameter] string $token): ?string
    {
        $this->roles->reset();
        try {
            return $this->changes->pending($tenant, $kind, $accountId, $token);
        } finally {
            $this->roles->assume($tenant->role);
        }
    }

    /**
     * Inside the caller's transaction: spends the link and writes the address.
     */
    public function confirm(TenantRecord $tenant, string $kind, string $accountId, #[\SensitiveParameter] string $token): string
    {
        $this->roles->reset();
        try {
            $locked = $this->changes->lock($tenant, $kind, $accountId, $token);
            if ($locked === null) {
                throw new \InvalidArgumentException(EmailChanges::EXPIRED);
            }
            $this->changes->consume($locked['id']);
        } finally {
            $this->roles->assume($tenant->role);
        }
        $this->emails->store($tenant, $kind, $accountId, $locked['email']);

        return $locked['email'];
    }

    private function refuseTaken(TenantRecord $tenant, string $email): void
    {
        try {
            $holder = $this->directory->find($email);
        } finally {
            $this->roles->assume($tenant->role);
        }
        if ($holder !== null) {
            throw new \InvalidArgumentException('That email is already used on another sign-in.');
        }
    }
}
