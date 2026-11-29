<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Admin;

use PerfectConsign\Bootstrap\SignInGate;
use PerfectConsign\Bootstrap\SignInLocked;
use PDO;

/**
 * Saves a new platform admin password: the hash, the next credentials
 * version, and the end of the sign-in count for that email.
 */
final class AdminPasswordSave
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly SignInGate $gate,
    ) {
    }

    /**
     * The current password a signed-in admin re-enters, checked through the
     * sign-in gate as an admin sign-in: a wrong one counts against the same
     * pair, address, and account limits, and a locked account is refused.
     */
    public function confirmCurrent(
        string $email,
        #[\SensitiveParameter] string $current,
        #[\SensitiveParameter] string $hash,
    ): void {
        try {
            $right = $this->gate->attemptAdmin($email, $current, static fn (): string => $hash);
        } catch (SignInLocked $locked) {
            throw new \InvalidArgumentException(SignInGate::LOCKED, 0, $locked);
        }
        if (!$right) {
            throw new \InvalidArgumentException('That password is wrong.');
        }
    }

    /**
     * @return string the new credentials version
     */
    public function save(string $adminId, string $email, #[\SensitiveParameter] string $hash): string
    {
        $update = $this->pdo->prepare(
            'UPDATE platform.admins
             SET password_hash = ?, credentials_version = credentials_version + 1
             WHERE id = ?::uuid
             RETURNING credentials_version'
        );
        $update->execute([$hash, $adminId]);
        $version = $update->fetchColumn();
        if (is_int($version)) {
            $version = (string) $version;
        }
        if (!is_string($version) || $version === '') {
            throw new \RuntimeException('the platform admin password could not be saved');
        }
        $this->gate->resetAdmin($email);

        return $version;
    }
}
