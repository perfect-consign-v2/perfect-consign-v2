<?php

declare(strict_types=1);

require_once dirname(__DIR__) . DIRECTORY_SEPARATOR . 'vendor' . DIRECTORY_SEPARATOR . 'autoload.php';

use PerfectConsign\Schema\TenantProvisioner;

if (!class_exists('TenantProvisioner', false)) {
    class_alias(TenantProvisioner::class, 'TenantProvisioner');
}

if (PHP_SAPI === 'cli' && isset($argv[0]) && realpath($argv[0]) === realpath(__FILE__)) {
    require_once __DIR__ . '/load-env.php';
    loadDotEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');
    $slug = $argv[1] ?? '';
    $displayName = $argv[2] ?? '';
    $timeZone = $argv[3] ?? '';
    if ($slug === '' || $displayName === '' || $timeZone === '') {
        fwrite(STDERR, "usage: php bin/provision-tenant.php <slug> <display name> <time zone, e.g. America/Chicago>\n");
        exit(1);
    }

    $host = getenv('PC2_DB_HOST');
    $port = getenv('PC2_DB_PORT');
    $name = getenv('PC2_DB_NAME');
    $user = getenv('PC2_DB_USER');
    $password = getenv('PC2_DB_PASSWORD');
    if (
        !is_string($host) || $host === ''
        || !is_string($port) || $port === ''
        || !is_string($name) || $name === ''
        || !is_string($user) || $user === ''
        || !is_string($password) || $password === ''
    ) {
        fwrite(STDERR, "PC2_DB_HOST, PC2_DB_PORT, PC2_DB_NAME, PC2_DB_USER, and PC2_DB_PASSWORD are required\n");
        exit(1);
    }

    $pdo = new PDO(
        'pgsql:host=' . $host . ';port=' . $port . ';dbname=' . $name,
        $user,
        $password,
        [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
    );
    try {
        $schema = (new TenantProvisioner($pdo, dirname(__DIR__) . DIRECTORY_SEPARATOR . 'sql'))->provision($slug, $displayName, $timeZone);
    } catch (Throwable $error) {
        fwrite(STDERR, $error->getMessage() . "\n");
        exit(1);
    }
    fwrite(STDOUT, $schema . "\n");
}
