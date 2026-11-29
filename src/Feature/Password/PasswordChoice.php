<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

final class PasswordChoice
{
    public function hash(#[\SensitiveParameter] string $password): string
    {
        if (strlen($password) < 8) {
            throw new \InvalidArgumentException('Use a password of at least 8 characters.');
        }
        return password_hash($password, PASSWORD_DEFAULT);
    }

    /**
     * A new password for an account whose current password was already
     * proven (through the sign-in gate, or by a reset link).
     */
    public function replacement(
        #[\SensitiveParameter] string $currentHash,
        #[\SensitiveParameter] string $password,
        #[\SensitiveParameter] string $confirm,
    ): string {
        if ($password !== $confirm) {
            throw new \InvalidArgumentException('Those new passwords do not match.');
        }
        if (password_verify($password, $currentHash)) {
            throw new \InvalidArgumentException('Choose a different password.');
        }

        return $this->hash($password);
    }
}
