<?php

declare(strict_types=1);

require_once __DIR__ . '/load-env.php';
require_once __DIR__ . '/provision-tenant.php';
require_once __DIR__ . '/wipe-tenant.php';

loadDotEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');

$host = getenv('PC2_DB_HOST');
$port = getenv('PC2_DB_PORT');
$name = getenv('PC2_DB_NAME');
$user = getenv('PC2_DB_USER');
$password = getenv('PC2_DB_PASSWORD');
if (!is_string($host) || $host === '') {
    $host = '127.0.0.1';
}
if (!is_string($port) || $port === '') {
    $port = '5436';
}
if (!is_string($name) || $name === '') {
    $name = 'consign';
}
if (!is_string($user) || $user === '') {
    $user = 'pc2';
}
if (!is_string($password) || $password === '') {
    $password = 'pc2';
}

$pdo = new PDO(
    'pgsql:host=' . $host . ';port=' . $port . ';dbname=' . $name,
    $user,
    $password,
    [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
);

$slug = 'race';
wipeTenant($pdo, $slug, 'race');
$provisioner = new TenantProvisioner($pdo, dirname(__DIR__) . DIRECTORY_SEPARATOR . 'sql');
$schema = $provisioner->provision($slug, 'Race', 'America/Los_Angeles');
fwrite(STDOUT, $schema . "\n");
