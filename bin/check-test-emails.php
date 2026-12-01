<?php

declare(strict_types=1);

/**
 * Fail if a test, proof, seed, demo, workflow or base SQL file names an email
 * address at a domain that could be real. Test mail must go to a name that
 * ends in .test or .example, so a slip can never reach a real inbox.
 *
 * Usage:
 *   php bin/check-test-emails.php
 *
 * A few files must name a real-looking domain on purpose. Each is listed in
 * ALLOWED below with the reason; nothing else is let through.
 */

$root = dirname(__DIR__);
chdir($root);

/**
 * File (from the project folder, with forward slashes) => domain => reason.
 */
const ALLOWED = [
    'tests/Shared/Mail/MailAddressTest.php' => [
        'example.ie' => 'proves a country domain is a valid address shape; the address is never mailed',
        'mail.example.co.uk' => 'proves a sub-domain under a two-part country domain is a valid address shape; never mailed',
    ],
    'sql/prove_mail_safety.sql' => [
        'example.com' => 'proves example.com is stopped as a test address',
        'example.net' => 'proves example.net is stopped as a test address',
        'mail.example.org' => 'proves a name under example.org is stopped as a test address',
        'nowhere.invalid' => 'proves .invalid is stopped as a test address',
        'box.localhost' => 'proves .localhost is stopped as a test address',
        'notexample.com' => 'proves a name that only contains example is not taken for a test address',
        'test.com' => 'proves a name that only starts with test is not taken for a test address',
        'example.com.au' => 'proves a name that only starts with example.com is not taken for a test address',
    ],
    'tests/Integration/Jobs/MailDevRecipientsTest.php' => [
        'mail.perfectconsign.com' => 'the dev recipient list refuses test addresses, so the check needs a real-looking one; it is only listed, never mailed',
    ],
    'tests/Feature/Mall/ReceiptMailDraftTest.php' => [
        'gmail.com' => 'the store Gmail setting only takes a gmail.com address; it is the sender, never a recipient',
    ],
    'tests/Feature/Mall/ReceiptMailSettingsCoverageTest.php' => [
        'gmail.com' => 'the store Gmail setting only takes a gmail.com address; it is the sender, never a recipient',
    ],
    'tests/Feature/Mall/MallMissCoverageTest.php' => [
        'gmail.com' => 'the store Gmail setting only takes a gmail.com address; it is the sender, never a recipient',
    ],
    'tests/Shared/Mail/GmailSenderCoverageTest.php' => [
        'gmail.com' => 'the store Gmail account signs in as a gmail.com address; it is the sender, never a recipient',
    ],
    'tests/Feature/Coverage/ListedLineCoverageTest.php' => [
        'gmail.com' => 'a stored store Gmail setting is a gmail.com address; it is the sender, never a recipient',
    ],
    'tests/Feature/Password/PasswordBoundaryTest.php' => [
        'gmail.com' => 'a stored store Gmail setting is a gmail.com address; it is the sender, never a recipient',
    ],
    'tests/Feature/Password/PasswordRequestTest.php' => [
        'gmail.com' => 'a stored store Gmail setting is a gmail.com address; it is the sender, never a recipient',
    ],
    'tests/Feature/SurvivorPinsTest.php' => [
        'gmail.com' => 'a stored store Gmail setting is a gmail.com address; it is the sender, never a recipient',
    ],
];

const SKIPPED_FOLDERS = ['tests/Codeception/Support/_generated'];

$files = [];
foreach (['bin', 'tests', '.github/workflows'] as $folder) {
    if (!is_dir($folder)) {
        continue;
    }
    $iterator = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($folder, FilesystemIterator::SKIP_DOTS));
    foreach ($iterator as $entry) {
        if ($entry instanceof SplFileInfo && $entry->isFile()) {
            $files[] = str_replace('\\', '/', $entry->getPathname());
        }
    }
}
$proofs = glob('sql/prove_*.sql');
if ($proofs === false) {
    fwrite(STDERR, "Could not list the proofs.\n");
    exit(2);
}
array_push($files, ...$proofs, ...['sql/000_platform.sql', 'sql/001_tenant.sql']);
$files = array_values(array_filter(
    array_unique($files),
    static function (string $file): bool {
        foreach (SKIPPED_FOLDERS as $folder) {
            if (str_starts_with($file, $folder . '/')) {
                return false;
            }
        }

        return true;
    },
));
sort($files);

$found = [];
$used = [];
foreach ($files as $file) {
    $text = file_get_contents($file);
    if ($text === false) {
        fwrite(STDERR, "Could not read {$file}\n");
        exit(2);
    }
    if (str_contains($text, "\0")) {
        continue;
    }
    if (preg_match_all('/(?<=[A-Za-z0-9._%+\'"-])@((?:[A-Za-z0-9-]+\.)+[A-Za-z][A-Za-z0-9-]*)/', $text, $matches, PREG_OFFSET_CAPTURE) === false) {
        fwrite(STDERR, "Could not scan {$file}\n");
        exit(2);
    }
    foreach ($matches[1] as [$domain, $offset]) {
        $domain = strtolower($domain);
        if (str_ends_with($domain, '.test') || str_ends_with($domain, '.example')) {
            continue;
        }
        if (isset(ALLOWED[$file][$domain])) {
            $used[$file][$domain] = true;
            continue;
        }
        $line = substr_count($text, "\n", 0, $offset) + 1;
        $found[] = "  {$file}:{$line}  @{$domain}";
    }
}

$stale = [];
foreach (ALLOWED as $file => $domains) {
    foreach (array_keys($domains) as $domain) {
        if (!isset($used[$file][$domain])) {
            $stale[] = "  {$file}  @{$domain}";
        }
    }
}

if ($found === [] && $stale === []) {
    echo 'Every email address in ' . count($files) . " test, proof, seed and workflow files ends in .test or .example.\n";
    exit(0);
}
if ($found !== []) {
    fwrite(STDERR, "Email addresses at a domain that could be real:\n" . implode("\n", $found) . "\n");
    fwrite(STDERR, "Use a name that ends in .test, such as ada@example.test or desk@other-store.test.\n");
}
if ($stale !== []) {
    fwrite(STDERR, "Allowed addresses that are no longer used; remove them from ALLOWED:\n" . implode("\n", $stale) . "\n");
}
exit(1);
