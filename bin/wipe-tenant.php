<?php

declare(strict_types=1);

/**
 * Removes one store through platform.wipe_tenant. The caller names the slug
 * twice so a variable cannot point it at the wrong store.
 */
function wipeTenant(PDO $pdo, string $slug, string $expectedSlug): void
{
    if ($slug !== $expectedSlug || preg_match('/^[a-z][a-z0-9-]{0,62}$/', $slug) !== 1) {
        throw new RuntimeException('refusing to remove ' . $slug);
    }
    $statement = $pdo->prepare('SELECT platform.wipe_tenant(?)');
    $statement->execute([$slug]);
}

if (PHP_SAPI === 'cli' && isset($argv[0]) && realpath((string) $argv[0]) === realpath(__FILE__)) {
    require_once __DIR__ . '/load-env.php';
    loadStallEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');
    $slug = $argv[1] ?? '';
    if ($slug === '' || isset($argv[2])) {
        fwrite(STDERR, "usage: php bin/wipe-tenant.php <slug>\n");
        exit(1);
    }

    $host = getenv('STALL_DB_HOST');
    $port = getenv('STALL_DB_PORT');
    $name = getenv('STALL_DB_NAME');
    $user = getenv('STALL_DB_USER');
    $password = getenv('STALL_DB_PASSWORD');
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
        $user = 'stall';
    }
    if (!is_string($password) || $password === '') {
        $password = 'stall';
    }

    $pdo = new PDO(
        'pgsql:host=' . $host . ';port=' . $port . ';dbname=' . $name,
        $user,
        $password,
        [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
    );
    try {
        $demo = $pdo->prepare("SELECT 1 FROM platform.reserved_slugs WHERE slug = ? AND kind = 'demo'");
        $demo->execute([$slug]);
        if ($demo->fetchColumn() === false) {
            throw new RuntimeException(
                $slug . ' is not a demo store. A customer\'s store is deleted from Admin, Tenants, '
                . 'with a second admin and a recent backup.'
            );
        }
        wipeTenant($pdo, $slug, $slug);
        if ($slug === 'mall' || $slug === 'shop') {
            require_once dirname(__DIR__) . '/vendor/autoload.php';
            $notes = (new PerfectConsign\Feature\Dev\DemoLoginEnsure())->ensureAfterWipe($pdo, $slug);
            foreach ($notes as $note) {
                fwrite(STDOUT, $note . "\n");
            }
        }
    } catch (Throwable $error) {
        fwrite(STDERR, $error->getMessage() . "\n");
        exit(1);
    }
    fwrite(STDOUT, $slug . "\n");
}
