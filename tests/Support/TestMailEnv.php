<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

/**
 * The suite never sends real mail. The developer's .env can hold the live
 * platform mail settings and the operator's address; a test that raises an
 * operator alert would then email the operator for real, once per alert kind
 * per test process (each process has its own alert throttle). Every run gets
 * no mail transport, operator address or SMTP server, exactly as CI has, and
 * again after anything reloads .env (ProbeMall). A test that needs one sets it
 * with putenv and puts it back.
 */
final class TestMailEnv
{
    public const CLEARED = [
        'STALL_PLATFORM_ADMIN_EMAIL',
        'STALL_SMTP_HOST',
        'STALL_SMTP_PORT',
        'STALL_SMTP_USERNAME',
        'STALL_SMTP_PASSWORD',
        'STALL_MAIL_FROM',
        'STALL_MAIL_TRANSPORT',
    ];

    public static function clear(): void
    {
        foreach (self::CLEARED as $name) {
            putenv($name);
        }
    }
}
