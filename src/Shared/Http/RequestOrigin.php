<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

use RuntimeException;

final class RequestOrigin
{
    /**
     * @param array<string, mixed> $server
     */
    public static function resolve(array $server, bool $https): string
    {
        $configured = getenv('PC2_PUBLIC_ORIGIN');
        if (is_string($configured) && preg_match('#\Ahttps?://[A-Za-z0-9.-]+(?::[0-9]{1,5})?\z#', $configured) === 1) {
            return $configured;
        }
        if (!self::allowHost()) {
            throw new RuntimeException('PC2_PUBLIC_ORIGIN is required');
        }
        $host = $server['HTTP_HOST'] ?? '';
        if (!is_string($host) || preg_match('/^[A-Za-z0-9.-]+(?::[0-9]{1,5})?$/', $host) !== 1) {
            throw new RuntimeException('PC2_PUBLIC_ORIGIN is required');
        }

        return ($https ? 'https' : 'http') . '://' . $host;
    }

    /**
     * The browser's Host header names the origin only on a local machine that
     * also turned PC2_ALLOW_HOST_ORIGIN on. Anywhere else a forged Host could
     * point a reset or sign-in link at someone else's site.
     */
    private static function allowHost(): bool
    {
        return AppEnvironment::currentLocal() && getenv('PC2_ALLOW_HOST_ORIGIN') === 'true';
    }
}
