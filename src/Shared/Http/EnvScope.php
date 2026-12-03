<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

/**
 * Which `.env` keys the web process may hold. The file also carries the
 * database owner's password, the worker and backup-source logins, and the
 * planting passwords that only the command-line tools use; a web request that
 * leaks its environment (a crash dump, a child process, a hostile extension)
 * must not hand those over. Every key the web code reads is listed here, and
 * EnvScopeTest fails when web code names a key this class does not classify.
 */
final class EnvScope
{
    /** @var list<string> */
    public const WEB = [
        'APP_ENV',
        'APP_DEBUG',
        'PC2_DB_HOST',
        'PC2_DB_PORT',
        'PC2_DB_NAME',
        'PC2_APP_PASSWORD',
        'PC2_BACKUP_PASSWORD',
        'PC2_BACKUP_DIR',
        'PC2_PG_DUMP',
        'PC2_PSQL',
        'PC2_SMTP_HOST',
        'PC2_SMTP_PORT',
        'PC2_SMTP_USERNAME',
        'PC2_SMTP_PASSWORD',
        'PC2_MAIL_FROM',
        'PC2_MAIL_TRANSPORT',
        'PC2_MAIL_FILE',
        'PC2_ALERT_DIR',
        'PC2_PLATFORM_ADMIN_EMAIL',
        'PC2_PUBLIC_ORIGIN',
        'PC2_ALLOW_HOST_ORIGIN',
        'PC2_TRUSTED_PROXIES',
        'PC2_ADMIN_PATH',
        'PC2_ADMIN_MFA_KEY',
        'PC2_ALLOW_TENANT_RESET',
        'PC_COVERAGE',
    ];

    /**
     * Reset Test Data rebuilds a demo store through the local database owner
     * and re-plants its owner sign-in, so the web process needs these only on
     * a local machine that turned that button on.
     *
     * @var list<string>
     */
    public const LOCAL_RESET = [
        'PC2_DB_USER',
        'PC2_DB_PASSWORD',
        'PC2_OWNER_EMAIL',
        'PC2_OWNER_PASSWORD',
        'PC2_SHOP_OWNER_EMAIL',
    ];

    /**
     * Keys only the command-line tools read. The web process never loads them.
     *
     * @var list<string>
     */
    public const CLI_ONLY = [
        'PC2_WORKER_PASSWORD',
        'PC2_PLATFORM_ADMIN_PASSWORD',
        'PC2_SOURCE_DB_HOST',
        'PC2_SOURCE_DB_PORT',
        'PC2_SOURCE_DB_NAME',
        'PC2_SOURCE_DB_PASSWORD',
        'PC2_ALLOW_PLATFORM_REINSTALL',
    ];

    /**
     * The part of a parsed `.env` the web process may load.
     *
     * @param array<string, string> $vars
     * @return array<string, string>
     */
    public static function web(array $vars): array
    {
        $allowed = self::WEB;
        if (self::localReset($vars)) {
            $allowed = [...$allowed, ...self::LOCAL_RESET];
        }
        $kept = [];
        foreach ($vars as $key => $value) {
            if (in_array($key, $allowed, true)) {
                $kept[$key] = $value;
            }
        }

        return $kept;
    }

    /**
     * @param array<string, string> $vars
     */
    private static function localReset(array $vars): bool
    {
        $reset = getenv('PC2_ALLOW_TENANT_RESET');
        $reset = is_string($reset) ? $reset : ($vars['PC2_ALLOW_TENANT_RESET'] ?? '');
        $environment = getenv('APP_ENV');
        $environment = is_string($environment) ? $environment : ($vars['APP_ENV'] ?? '');

        return $reset === '1' && AppEnvironment::local($environment);
    }
}
