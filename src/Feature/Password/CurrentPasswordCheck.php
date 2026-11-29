<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

use PerfectConsign\Bootstrap\SignInAccount;
use PerfectConsign\Bootstrap\SignInCheck;
use PerfectConsign\Bootstrap\SignInGate;
use PerfectConsign\Bootstrap\SignInLocked;

/**
 * Re-entering the current password on the Password page, checked as a
 * sign-in to that store account: a wrong one counts against the same pair,
 * address, and account limits as the door at `/`, and a locked account is
 * refused. The gate commits its own count, so a refusal stays counted.
 * The caller runs this with the mall role set aside (the gate's functions
 * belong to the web role) and has already read the stored hash.
 */
final class CurrentPasswordCheck
{
    public function __construct(private readonly SignInGate $gate)
    {
    }

    public function confirm(
        string $tenantId,
        string $username,
        #[\SensitiveParameter] string $current,
        #[\SensitiveParameter] string $hash,
    ): void {
        if (preg_match('/^[a-z][a-z0-9-]{0,62}$/', $username) !== 1) {
            throw new \InvalidArgumentException('That sign-in was not found.');
        }
        try {
            $right = $this->gate->attempt(
                SignInAccount::store($tenantId, $username),
                $current,
                static fn (): SignInCheck => password_verify($current, $hash) ? SignInCheck::Right : SignInCheck::Wrong,
            );
        } catch (SignInLocked $locked) {
            throw new \InvalidArgumentException(SignInGate::LOCKED, 0, $locked);
        }
        if (!$right) {
            throw new \InvalidArgumentException('That password is wrong.');
        }
    }
}
