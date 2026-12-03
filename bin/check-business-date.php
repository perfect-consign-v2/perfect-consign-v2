<?php

declare(strict_types=1);

/**
 * Fail if anything works out the store's "today" on its own.
 *
 * The store has one business date: public.stall_business_date() in
 * sql/001_tenant.sql. Every rule, report, screen, job, proof and test asks that
 * function (PHP asks it through MallDay::today()). A second copy of the
 * calculation can drift from the first, and nothing can then run the store as
 * of a chosen day, so a copy is refused here:
 *
 * - SQL that turns a clock (clock_timestamp(), now(), CURRENT_TIMESTAMP,
 *   statement_timestamp(), transaction_timestamp(), LOCALTIMESTAMP) into the
 *   store's local time with its time_zone;
 * - CURRENT_DATE, which is the database session's date and not the store's;
 * - PHP that builds "now" or today's date from the web server's clock, except
 *   in the few files listed in ALLOWED_PHP with the reason.
 *
 * Usage:
 *   php bin/check-business-date.php
 */

$root = dirname(__DIR__);
chdir($root);

const DEFINITION_FILE = 'sql/001_tenant.sql';

/**
 * File => reason. These read the web server's clock for something that is not
 * the store's business date.
 */
const ALLOWED_PHP = [
    'src/Shared/Web/NavClock.php' => 'the ticking clock shown in the menu bar; display only',
    'src/Feature/Dashboard/DashboardController.php' => 'the hour of the day for the greeting; display only',
    'tests/Feature/Coverage/GapLineCoverageTest.php' => 'checks the greeting against the hour on the store clock; display only',
    'tests/Support/StoreToday.php' => 'what a test double answers in place of stall_business_date()',
];

/**
 * File => reason. Each names the patterns on purpose.
 */
const ALLOWED_SQL = [
    'sql/prove_business_date.sql' => 'searches the installed store for copies, so it spells out what it searches for',
];

const SKIPPED_FOLDERS = ['tests/Codeception/Support/_generated', 'vendor'];

const CLOCK_TO_STORE_ZONE = '/(?:clock_timestamp\(\)|now\(\)|current_timestamp|statement_timestamp\(\)|transaction_timestamp\(\)|localtimestamp)'
    . '\s*\)?\s*at\s+time\s+zone\s*\(?\s*(?:select\s+(?:\w+\.)?time_zone|(?:mall\w*\.)?time_zone\b)/i';

const SESSION_DATE = '/\bcurrent_date\b/i';

// "now" on the server's default zone or on a store zone, or date('Y-m-d') with
// no timestamp. A UTC instant (a backup's file time) is not a store date.
const PHP_SERVER_TODAY = '/new\s+\\\\?DateTime(?:Immutable)?\(\s*[\'"](?:now|today)[\'"]\s*(?:\)|,\s*new\s+\\\\?DateTimeZone\(\s*(?![\'"]UTC[\'"]))'
    . '|\bdate\(\s*[\'"]Y-m-d[\'"]\s*\)/';

/**
 * @return list<string>
 */
function businessDateFiles(): array
{
    $files = [];
    foreach (['src', 'bin', 'tests'] as $folder) {
        $iterator = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($folder, FilesystemIterator::SKIP_DOTS));
        foreach ($iterator as $entry) {
            if (!$entry instanceof SplFileInfo || !$entry->isFile()) {
                continue;
            }
            $file = str_replace('\\', '/', $entry->getPathname());
            if (str_ends_with($file, '.php') || str_ends_with($file, '.sql')) {
                $files[] = $file;
            }
        }
    }
    $sql = glob('sql/*.sql');
    if ($sql === false) {
        fwrite(STDERR, "Could not list the SQL files.\n");
        exit(2);
    }
    foreach ($sql as $file) {
        if ($file !== 'sql/000_platform.sql') {
            $files[] = $file;
        }
    }
    $files = array_values(array_filter(
        array_unique($files),
        static function (string $file): bool {
            foreach (SKIPPED_FOLDERS as $folder) {
                if (str_starts_with($file, $folder . '/')) {
                    return false;
                }
            }

            return $file !== 'bin/check-business-date.php' && !isset(ALLOWED_SQL[$file]);
        },
    ));
    sort($files);

    return $files;
}

/**
 * Takes the one definition out of the installer, so only copies are left to find.
 */
function withoutDefinition(string $text): string
{
    $pattern = '/CREATE FUNCTION public\.stall_business_date\(\) RETURNS date\R.*?\R\$\$;\R/s';
    $count = preg_match_all($pattern, $text);
    if ($count !== 1) {
        fwrite(STDERR, DEFINITION_FILE . " must define public.stall_business_date() exactly once; found {$count}.\n");
        exit(1);
    }

    return (string) preg_replace($pattern, '', $text);
}

/**
 * @return list<string>
 */
function businessDateFindings(string $file, string $text): array
{
    $found = [];
    $lines = preg_split('/\R/', $text);
    if ($lines === false) {
        return [$file . ': could not be read as lines'];
    }
    $isPhp = str_ends_with($file, '.php');
    foreach ($lines as $index => $line) {
        $where = $file . ':' . ($index + 1);
        if (preg_match(CLOCK_TO_STORE_ZONE, $line) === 1) {
            $found[] = $where . ': works out the store\'s date from a clock; call stall_business_date()';
        }
        if (preg_match(SESSION_DATE, $line) === 1) {
            $found[] = $where . ': CURRENT_DATE is the session\'s date, not the store\'s; call stall_business_date()';
        }
        if ($isPhp && !isset(ALLOWED_PHP[$file]) && preg_match(PHP_SERVER_TODAY, $line) === 1) {
            $found[] = $where . ': reads the web server\'s clock for a date; use MallDay::today()';
        }
    }

    return $found;
}

$findings = [];
foreach (businessDateFiles() as $file) {
    $text = file_get_contents($file);
    if ($text === false) {
        fwrite(STDERR, "Could not read {$file}.\n");
        exit(2);
    }
    if ($file === DEFINITION_FILE) {
        $text = withoutDefinition($text);
    }
    array_push($findings, ...businessDateFindings($file, $text));
}

foreach ([...array_keys(ALLOWED_PHP), ...array_keys(ALLOWED_SQL)] as $file) {
    if (!is_file($file)) {
        $findings[] = $file . ': allowed above but no longer exists; remove it from the list';
    }
}

if ($findings !== []) {
    fwrite(STDERR, "The store's date is worked out outside stall_business_date():\n");
    foreach ($findings as $finding) {
        fwrite(STDERR, '  ' . $finding . "\n");
    }
    exit(1);
}

echo "check-business-date: every store date comes from stall_business_date().\n";
