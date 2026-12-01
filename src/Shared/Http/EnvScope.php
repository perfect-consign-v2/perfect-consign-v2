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
        'STALL_DB_HOST',
        'STALL_DB_PORT',
        'STALL_DB_NAME',
        'STALL_APP_PASSWORD',
        'STALL_BACKUP_PASSWORD',
        'STALL_BACKUP_DIR',
        'STALL_PG_DUMP',
        'STALL_PSQL',
        'STALL_GMAIL_ADDRESS',
        'STALL_GMAIL_APP_PASSWORD',
        'STALL_SMTP_HOST',
        'STALL_SMTP_PORT',
        'STALL_SMTP_USERNAME',
        'STALL_SMTP_PASSWORD',
        'STALL_MAIL_FROM',
        'STALL_MAIL_TRANSPORT',
        'STALL_MAIL_KEY',
        'STALL_MAIL_FILE',
        'STALL_ALERT_DIR',
        'STALL_PLATFORM_ADMIN_EMAIL',
        'STALL_PUBLIC_ORIGIN',
        'STALL_ALLOW_HOST_ORIGIN',
        'STALL_TRUSTED_PROXIES',
        'STALL_ADMIN_PATH',
        'STALL_ADMIN_MFA_KEY',
        'STALL_ALLOW_TENANT_RESET',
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
        'STALL_DB_USER',
        'STALL_DB_PASSWORD',
        'STALL_OWNER_EMAIL',
        'STALL_OWNER_PASSWORD',
        'STALL_SHOP_OWNER_EMAIL',
    ];

    /**
     * Keys only the command-line tools read. The web process never loads them.
     *
     * @var list<string>
     */
    public const CLI_ONLY = [
        'STALL_WORKER_PASSWORD',
        'STALL_PLATFORM_ADMIN_PASSWORD',
        'STALL_SOURCE_DB_HOST',
        'STALL_SOURCE_DB_PORT',
        'STALL_SOURCE_DB_NAME',
        'STALL_SOURCE_DB_PASSWORD',
        'STALL_ALLOW_PLATFORM_REINSTALL',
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
        $reset = getenv('STALL_ALLOW_TENANT_RESET');
        $reset = is_string($reset) ? $reset : ($vars['STALL_ALLOW_TENANT_RESET'] ?? '');
        $environment = getenv('APP_ENV');
        $environment = is_string($environment) ? $environment : ($vars['APP_ENV'] ?? '');

        return $reset === '1' && AppEnvironment::local($environment);
    }
}
