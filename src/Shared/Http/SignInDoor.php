<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

/**
 * The pages a person uses to get in: the email sign-in at `/`, the password
 * reset pages, and the consignor entry. A probe ban does not close these,
 * because a store's staff often share one address (the shop's wifi, a mall
 * NAT) with whoever tripped the ban. Each of them already counts attempts per
 * account and per address on its own. A scanner user-agent is still refused
 * here.
 */
final class SignInDoor
{
    private const PATHS = [
        '#\A/(?:forgot)?\z#',
        '#\A/[a-z][a-z0-9-]{0,62}/forgot\z#',
        '#\A/[a-z][a-z0-9-]{0,62}/reset/[A-Za-z0-9_-]{43}\z#',
        '#\A/[a-z][a-z0-9-]{0,62}/consignor/enter(?:/[0-9a-f]{64})?\z#',
    ];

    public static function matches(Request $request): bool
    {
        if (!in_array($request->method, ['GET', 'POST'], true)) {
            return false;
        }
        foreach (self::PATHS as $pattern) {
            if (preg_match($pattern, $request->path) === 1) {
                return true;
            }
        }

        return false;
    }
}
