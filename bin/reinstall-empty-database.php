<?php

declare(strict_types=1);

/**
 * Drop and recreate PC2_DB_NAME so the two-installer baseline can provision.
 * Refused unless PC2_ALLOW_PLATFORM_REINSTALL=true. That flag is the gate:
 * disposable demos often use APP_ENV=production for the route manifest cache.
 * Refused always once sql/PRODUCTION_BASELINE exists: real stores' books are never
 * wiped to reinstall.
 *
 *   php bin/reinstall-empty-database.php
 *   php bin/provision-platform.php
 *   php bin/seed-mall.php
 */

require_once __DIR__ . '/load-env.php';

loadDotEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');

if (is_file(dirname(__DIR__) . DIRECTORY_SEPARATOR . 'sql' . DIRECTORY_SEPARATOR . 'PRODUCTION_BASELINE')) {
    fwrite(STDERR, "sql/PRODUCTION_BASELINE exists: this schema holds real stores and is never reinstalled\n");
    exit(1);
}

$allow = getenv('PC2_ALLOW_PLATFORM_REINSTALL');
if (!is_string($allow) || !in_array(strtolower($allow), ['1', 'true', 'yes'], true)) {
    fwrite(STDERR, "PC2_ALLOW_PLATFORM_REINSTALL=true is required\n");
    exit(1);
}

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
if (preg_match('/^[a-z][a-z0-9_]*$/', $name) !== 1) {
    fwrite(STDERR, "PC2_DB_NAME is not a safe database name\n");
    exit(1);
}

$pdo = new PDO(
    'pgsql:host=' . $host . ';port=' . $port . ';dbname=postgres',
    $user,
    $password,
    [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
);

$pdo->exec(
    "SELECT pg_terminate_backend(pid)
     FROM pg_stat_activity
     WHERE datname = " . $pdo->quote($name) . "
       AND pid <> pg_backend_pid()"
);
$pdo->exec('DROP DATABASE IF EXISTS ' . $name);
$pdo->exec('CREATE DATABASE ' . $name . ' OWNER ' . $user);

// The database roles were renamed from stall_* to pc2_* on 2026-12-03. Roles
// belong to the server, not the database, so a reinstall would leave the old
// ones behind, logins and passwords included. Drop any that are left; one that
// still owns something elsewhere on the server is named, not forced.
foreach (['stall_app', 'stall_worker', 'stall_backup', 'stall_vendor', 'stall_vendor_entry', 'stall_provisioner', 'stall_poster'] as $old) {
    $present = $pdo->prepare('SELECT 1 FROM pg_roles WHERE rolname = ?');
    $present->execute([$old]);
    if ($present->fetchColumn() === false) {
        continue;
    }
    try {
        $pdo->exec('DROP ROLE ' . $old);
        fwrite(STDOUT, "dropped the old role {$old}\n");
    } catch (PDOException $error) {
        fwrite(STDERR, "the old role {$old} was kept: " . $error->getMessage() . "\n");
    }
}

fwrite(STDOUT, "database {$name} recreated; run provision-platform then seed-mall\n");
