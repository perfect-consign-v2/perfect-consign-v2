<?php

declare(strict_types=1);

require dirname(__DIR__) . '/vendor/autoload.php';
require dirname(__DIR__) . '/bin/load-env.php';

loadStallEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');
PerfectConsign\Tests\Support\AdminDoor::ensure();
installTestMailbox();
installTestAdminMfaKey();
putenv('STALL_ALERT_DIR=' . sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'stall-alerts-' . getmypid());

/**
 * The suite never sends real mail. bootstrap loads the developer's .env, which
 * can hold the live platform mail settings and the operator's address; a test
 * that raises an operator alert would then email the operator for real, once
 * per alert kind per test process (each process has its own alert throttle).
 * Every run gets the same placeholder mailbox and no operator address or SMTP
 * server, exactly as CI has. A test that needs one sets it with putenv and
 * puts it back.
 */
function installTestMailbox(): void
{
    $key = getenv('STALL_MAIL_KEY');
    if (!is_string($key) || $key === '') {
        putenv('STALL_MAIL_KEY=' . sodium_bin2base64(str_repeat('k', SODIUM_CRYPTO_SECRETBOX_KEYBYTES), SODIUM_BASE64_VARIANT_ORIGINAL));
    }
    putenv('STALL_GMAIL_ADDRESS=ci-mailbox@example.test');
    putenv('STALL_GMAIL_APP_PASSWORD=ci-mailbox-password');
    $unset = [
        'STALL_PLATFORM_ADMIN_EMAIL',
        'STALL_SMTP_HOST',
        'STALL_SMTP_PORT',
        'STALL_SMTP_USERNAME',
        'STALL_SMTP_PASSWORD',
        'STALL_MAIL_FROM',
        'STALL_MAIL_TRANSPORT',
    ];
    foreach ($unset as $name) {
        putenv($name);
    }
}

function installTestAdminMfaKey(): void
{
    $key = getenv('STALL_ADMIN_MFA_KEY');
    if (is_string($key) && $key !== '') {
        return;
    }
    putenv(
        'STALL_ADMIN_MFA_KEY=' . sodium_bin2base64(
            str_repeat('m', SODIUM_CRYPTO_SECRETBOX_KEYBYTES),
            SODIUM_BASE64_VARIANT_ORIGINAL
        )
    );
}

$coverage = getenv('PC_COVERAGE');
if (!is_string($coverage) || $coverage === '') {
    return;
}
if (!is_dir($coverage) && !mkdir($coverage, 0755, true) && !is_dir($coverage)) {
    fwrite(STDERR, "coverage directory could not be created\n");
    exit(1);
}
if (getenv('PC_MUTATE_COVERING') === '1') {
    return;
}
if (!function_exists('xdebug_start_code_coverage') || !defined('XDEBUG_FILTER_CODE_COVERAGE')) {
    return;
}
xdebug_set_filter(
    XDEBUG_FILTER_CODE_COVERAGE,
    XDEBUG_PATH_INCLUDE,
    [dirname(__DIR__) . DIRECTORY_SEPARATOR . 'src']
);
xdebug_start_code_coverage();
register_shutdown_function(static function () use ($coverage): void {
    if (!function_exists('xdebug_get_code_coverage')) {
        return;
    }
    $data = xdebug_get_code_coverage();
    xdebug_stop_code_coverage(false);
    if (!is_array($data)) {
        return;
    }
    $src = strtolower(str_replace('\\', '/', dirname(__DIR__) . '/src/'));
    $kept = [];
    foreach ($data as $file => $lines) {
        if (!is_string($file) || !is_array($lines)) {
            continue;
        }
        $real = realpath($file);
        if ($real === false) {
            continue;
        }
        $key = strtolower(str_replace('\\', '/', $real));
        if (!str_starts_with($key, $src)) {
            continue;
        }
        $kept[$real] = $lines;
    }
    $written = file_put_contents(
        $coverage . DIRECTORY_SEPARATOR . 'process-' . bin2hex(random_bytes(8)) . '.php',
        '<?php return ' . var_export($kept, true) . ";\n"
    );
    if ($written === false) {
        fwrite(STDERR, "coverage dump failed\n");
    }
});
