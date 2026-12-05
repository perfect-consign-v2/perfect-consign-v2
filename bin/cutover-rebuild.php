<?php

declare(strict_types=1);

/**
 * Rebuilds Becca's Bargains in PC2 from the copy of her PC1 store, from
 * scratch, as often as wanted (plan claude/plan-2026-12-03-becca-cutover.md,
 * P5; docs/business-rules.md, Moving a store from PC1).
 *
 *   php bin/cutover-rebuild.php            (the newest copy under var/cutover/beccas-bargains/)
 *   php bin/cutover-rebuild.php <copy folder>
 *
 * It wipes the rehearsal store (only a store marked as being moved can be
 * wiped this way), makes it again with Becca's own sign-in, brings in every
 * vendor, customer, booth, stay and item as they stood at the cut, posts the
 * opening, and replays the days after the cut through PC2's own desk. Anything
 * entered in the store since the last rebuild is gone. Mail from the store
 * reaches only its owner. A refusal stops the rebuild and says why; nothing
 * is forced.
 */

require_once __DIR__ . '/load-env.php';
require_once __DIR__ . '/provision-tenant.php';
require_once dirname(__DIR__) . '/vendor/autoload.php';
foreach (['CutoverSnapshot', 'CutoverPlan', 'CutoverRow', 'CutoverRefusal', 'CutoverDays', 'CutoverDesk', 'CutoverKeys', 'CutoverReport', 'CutoverItems', 'CutoverBalances', 'CutoverBuild', 'CutoverReplay'] as $part) {
    require_once __DIR__ . '/' . $part . '.php';
}

if (PHP_SAPI !== 'cli') {
    exit(1);
}

loadDotEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');

$settings = [];
foreach (['PC2_DB_HOST', 'PC2_DB_PORT', 'PC2_DB_NAME', 'PC2_DB_USER', 'PC2_DB_PASSWORD'] as $setting) {
    $value = getenv($setting);
    if (!is_string($value) || $value === '') {
        fwrite(STDERR, $setting . " is required\n");
        exit(1);
    }
    $settings[$setting] = $value;
}

$root = dirname(__DIR__);
$plan = CutoverPlan::beccas();
$started = microtime(true);
$report = new CutoverReport();
$copy = null;
try {
    $copy = isset($argv[1]) ? CutoverSnapshot::open($argv[1]) : CutoverSnapshot::latest($root, $plan->pc1Slug);
    fwrite(STDOUT, 'copy of PC1 read at ' . $copy->readAt() . "\n");
    $pdo = new PDO(
        'pgsql:host=' . $settings['PC2_DB_HOST'] . ';port=' . $settings['PC2_DB_PORT'] . ';dbname=' . $settings['PC2_DB_NAME'],
        $settings['PC2_DB_USER'],
        $settings['PC2_DB_PASSWORD'],
        // Each statement goes to the server with its values in one round trip
        // (no named prepare, no DEALLOCATE): the values still travel apart from
        // the SQL. A store's database can be a long way off (the demo's is), and
        // the rebuild makes hundreds of thousands of statements.
        [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, Pdo\Pgsql::ATTR_DISABLE_PREPARES => true],
    );
    $keys = new CutoverKeys();
    $build = new CutoverBuild($pdo, $copy, $plan, $keys, $report);
    // Checked before the store is wiped, so a copy the load cannot carry
    // leaves the store as it was.
    CutoverReplay::refuseGiveBacks($copy, $build->cutEnd(), $build->zone());
    $schema = $build->store($root . DIRECTORY_SEPARATOR . 'sql');
    fwrite(STDOUT, 'store ' . $plan->slug . ' made (' . $schema . ")\n");
    $days = new CutoverDays($pdo, $schema);
    $desk = new CutoverDesk($pdo);
    $build->build($days, $desk);
    fwrite(STDOUT, 'opening posted for the close of ' . $plan->cutDay . "\n");
    (new CutoverReplay($copy, $plan, $build, $keys, $report))->replay($days, $desk);
    fwrite(STDOUT, 'replayed through ' . $plan->throughDay . "\n");
    $build->exemptions($days, $desk);
    $written = $report->write($copy->directory() . '/..');
    fwrite(STDOUT, 'load report: ' . $written . "\n");
} catch (CutoverRefusal $refusal) {
    fwrite(STDERR, "PC2 refused a PC1 event, so the rebuild stopped:\n  " . $refusal->getMessage() . "\n");
    if ($copy instanceof CutoverSnapshot) {
        fwrite(STDERR, 'load report so far: ' . $report->write($copy->directory() . '/..') . "\n");
    }
    if (getenv('CUTOVER_TRACE') === '1') {
        // Where in PC2's code the refusal came from (for whoever is fixing the mapping).
        fwrite(STDERR, ($refusal->getPrevious() ?? $refusal)->getTraceAsString() . "\n");
    }
    exit(1);
} catch (Throwable $error) {
    fwrite(STDERR, 'the rebuild stopped: ' . $error->getMessage() . "\n");
    exit(1);
}
fwrite(STDOUT, sprintf("done in %.0f seconds. Becca signs in at / with her PC1 email and password.\n", microtime(true) - $started));
