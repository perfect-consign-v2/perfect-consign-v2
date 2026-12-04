<?php

declare(strict_types=1);

if (PHP_SAPI !== 'cli' || !isset($argv[0]) || realpath($argv[0]) !== realpath(__FILE__)) {
    return;
}

require_once __DIR__ . '/load-env.php';
loadDotEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');

// The web login is required. The worker and backup logins get a password only
// when .env names one: a host that runs no worker leaves that login unable to
// sign in, which is safe, and says so.
$password = getenv('PC2_APP_PASSWORD');
$backupPassword = getenv('PC2_BACKUP_PASSWORD');
$workerPassword = getenv('PC2_WORKER_PASSWORD');
$host = getenv('PC2_DB_HOST');
$port = getenv('PC2_DB_PORT');
$name = getenv('PC2_DB_NAME');
$user = getenv('PC2_DB_USER');
$adminPassword = getenv('PC2_DB_PASSWORD');
if (!is_string($password) || $password === '') {
    fwrite(STDERR, "PC2_APP_PASSWORD is required\n");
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
$logins = [
    'pc2_app' => $password,
    'pc2_backup' => is_string($backupPassword) ? $backupPassword : '',
    'pc2_worker' => is_string($workerPassword) ? $workerPassword : '',
];
$settings = ['pc2_app' => 'PC2_APP_PASSWORD', 'pc2_backup' => 'PC2_BACKUP_PASSWORD', 'pc2_worker' => 'PC2_WORKER_PASSWORD'];
foreach ($logins as $role => $secret) {
    $found = $pdo->prepare('SELECT 1 FROM pg_roles WHERE rolname = ?');
    $found->execute([$role]);
    if ($found->fetchColumn() === false) {
        fwrite(STDERR, $role . " is missing. Apply sql/000_platform.sql first.\n");
        exit(1);
    }
    if ($secret === '') {
        fwrite(STDOUT, $settings[$role] . ' is not set; ' . $role . " cannot log in\n");
        continue;
    }
    $pdo->exec('ALTER ROLE ' . $role . ' LOGIN PASSWORD ' . $pdo->quote($secret));
    fwrite(STDOUT, $role . " can log in\n");
}
