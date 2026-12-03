<?php

declare(strict_types=1);

if (PHP_SAPI !== 'cli' || !isset($argv[0]) || realpath((string) $argv[0]) !== realpath(__FILE__)) {
    return;
}

require_once __DIR__ . '/load-env.php';
require_once dirname(__DIR__) . '/vendor/autoload.php';
loadDotEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');

use PerfectConsign\Feature\Password\PasswordChoice;

$email = getenv('PC2_PLATFORM_ADMIN_EMAIL');
$password = getenv('PC2_PLATFORM_ADMIN_PASSWORD');
if (!is_string($email) || trim($email) === '') {
    fwrite(STDERR, "PC2_PLATFORM_ADMIN_EMAIL is required\n");
    exit(1);
}
if (!is_string($password) || $password === '') {
    fwrite(STDERR, "PC2_PLATFORM_ADMIN_PASSWORD is required\n");
    exit(1);
}
$email = strtolower(trim($email));
if (preg_match('/^[^@\s]+@[^@\s]+\.[^@\s]+$/', $email) !== 1 || strlen($email) > 200) {
    fwrite(STDERR, "PC2_PLATFORM_ADMIN_EMAIL is not a usable email\n");
    exit(1);
}

$host = getenv('PC2_DB_HOST');
$port = getenv('PC2_DB_PORT');
$name = getenv('PC2_DB_NAME');
$user = getenv('PC2_DB_USER');
$adminPassword = getenv('PC2_DB_PASSWORD');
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
    fwrite(STDERR, "PC2_DB_PASSWORD is required\n");
    exit(1);
}
if (str_contains($host, ';') || str_contains($name, ';')) {
    fwrite(STDERR, "PC2_DB_HOST or PC2_DB_NAME is invalid\n");
    exit(1);
}
if (!ctype_digit($port) || (int) $port < 1 || (int) $port > 65535) {
    fwrite(STDERR, "PC2_DB_PORT is invalid\n");
    exit(1);
}

$pdo = new PDO(
    'pgsql:host=' . $host . ';port=' . $port . ';dbname=' . $name,
    $user,
    $adminPassword,
    [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
);
$current = $pdo->prepare(
    'SELECT id::text AS id, password_hash
     FROM platform.admins
     WHERE lower(email) = lower(?)'
);
$current->execute([$email]);
$existing = $current->fetch(PDO::FETCH_ASSOC);
if (is_array($existing) && passwordMatches($password, $existing['password_hash'] ?? null)) {
    fwrite(STDOUT, "platform admin unchanged\n");
    exit(0);
}

try {
    $hash = (new PasswordChoice())->hash($password);
} catch (InvalidArgumentException $error) {
    fwrite(STDERR, $error->getMessage() . "\n");
    exit(1);
}

$statement = $pdo->prepare(
    'INSERT INTO platform.admins (id, email, password_hash)
     VALUES (uuidv7(), ?, ?)
     ON CONFLICT (email) DO UPDATE
        SET password_hash = EXCLUDED.password_hash,
            credentials_version = platform.admins.credentials_version + 1'
);
$statement->execute([$email, $hash]);
fwrite(STDOUT, "platform admin saved\n");

function passwordMatches(string $password, mixed $hash): bool
{
    return is_string($hash) && $hash !== '' && password_verify($password, $hash);
}
