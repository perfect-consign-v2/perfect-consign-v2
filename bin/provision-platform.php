<?php

declare(strict_types=1);

require_once __DIR__ . '/load-env.php';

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

require_once dirname(__DIR__) . '/vendor/autoload.php';

try {
    $migrator = new \PerfectConsign\Schema\SchemaMigrator(
        $pdo,
        new \PerfectConsign\Schema\SchemaCatalog(dirname(__DIR__) . DIRECTORY_SEPARATOR . 'sql')
    );
    $migrator->migratePlatform();
    // Roles and platform objects tenants grant to (pc2_vendor_entry, etc.).
    $migrator->migratePlatformAfter();
    // Outside the live site mail reaches only the dev recipient list; start it with the platform admin.
    (new \PerfectConsign\Shared\Mail\MailDevRecipients($pdo))->seedPlatformAdmin();
} catch (Throwable $error) {
    fwrite(STDERR, $error->getMessage() . "\n");
    exit(1);
}

fwrite(STDOUT, "platform current\n");
