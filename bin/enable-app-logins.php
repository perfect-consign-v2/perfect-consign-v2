<?php

declare(strict_types=1);

if (PHP_SAPI !== 'cli' || !isset($argv[0]) || realpath($argv[0]) !== realpath(__FILE__)) {
    return;
}

require_once __DIR__ . '/load-env.php';
loadDotEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');

$password = getenv('PC2_APP_PASSWORD');
$backupPassword = getenv('PC2_BACKUP_PASSWORD');
$workerPassword = getenv('PC2_WORKER_PASSWORD');
$host = getenv('PC2_DB_HOST');
$port = getenv('PC2_DB_PORT');
$name = getenv('PC2_DB_NAME');
$user = getenv('PC2_DB_USER');
$adminPassword = getenv('PC2_DB_PASSWORD');
if (
    !is_string($password) || $password === ''
    || !is_string($backupPassword) || $backupPassword === ''
    || !is_string($workerPassword) || $workerPassword === ''
) {
    fwrite(STDERR, "PC2_APP_PASSWORD, PC2_BACKUP_PASSWORD, and PC2_WORKER_PASSWORD are required\n");
    exit(1);
}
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
if (!is_string($adminPassword) || $adminPassword === '') {
    $adminPassword = 'pc2';
}

$pdo = new PDO(
    'pgsql:host=' . $host . ';port=' . $port . ';dbname=' . $name,
    $user,
    $adminPassword,
    [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
);
$backupRole = $pdo->query("SELECT 1 FROM pg_roles WHERE rolname = 'pc2_backup'");
if ($backupRole === false || $backupRole->fetchColumn() === false) {
    fwrite(STDERR, "pc2_backup is missing. Apply sql/000_platform.sql first.\n");
    exit(1);
}
$workerRole = $pdo->query("SELECT 1 FROM pg_roles WHERE rolname = 'pc2_worker'");
if ($workerRole === false || $workerRole->fetchColumn() === false) {
    fwrite(STDERR, "pc2_worker is missing. Apply sql/000_platform.sql first.\n");
    exit(1);
}
$pdo->exec('ALTER ROLE pc2_app LOGIN PASSWORD ' . $pdo->quote($password));
$pdo->exec('ALTER ROLE pc2_backup LOGIN PASSWORD ' . $pdo->quote($backupPassword));
$pdo->exec('ALTER ROLE pc2_worker LOGIN PASSWORD ' . $pdo->quote($workerPassword));
fwrite(STDOUT, "pc2_app can log in\n");
fwrite(STDOUT, "pc2_backup can log in\n");
fwrite(STDOUT, "pc2_worker can log in\n");
