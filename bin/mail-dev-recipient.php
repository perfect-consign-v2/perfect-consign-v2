<?php

declare(strict_types=1);

/**
 * List, add, or remove the real addresses mail may reach outside the live site
 * (platform.mail_dev_recipients). The live site ignores this list.
 *
 *   php bin/mail-dev-recipient.php list
 *   php bin/mail-dev-recipient.php add <email> [admin email] [note]
 *   php bin/mail-dev-recipient.php remove <email> [admin email]
 *
 * The admin email names who made the change in the admin audit, as
 * bin/lift-probe-ban.php does. It defaults to STALL_PLATFORM_ADMIN_EMAIL and
 * must belong to a platform admin.
 */

if (PHP_SAPI !== 'cli' || !isset($argv[0]) || realpath((string) $argv[0]) !== realpath(__FILE__)) {
    return;
}

require_once __DIR__ . '/load-env.php';
require_once dirname(__DIR__) . '/vendor/autoload.php';
loadStallEnv(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');

use PerfectConsign\Feature\Admin\AdminAudit;
use PerfectConsign\Feature\Backup\BackupConnection;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Shared\Http\RequestId;
use PerfectConsign\Shared\Mail\MailDevRecipients;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;

const MAIL_DEV_RECIPIENT_USAGE = 'use: list | add <email> [admin email] [note] | remove <email> [admin email]';

$command = $argv[1] ?? 'list';
$address = $argv[2] ?? null;

try {
    $pdo = BackupConnection::admin()->pdo();
    $list = new MailDevRecipients($pdo);
    if ($command === 'list') {
        mailDevRecipientList($list);
        exit(0);
    }
    if (($command !== 'add' && $command !== 'remove') || !is_string($address)) {
        throw new RuntimeException(MAIL_DEV_RECIPIENT_USAGE);
    }
    $address = $list->normalized($address);
    $admin = mailDevRecipientAdmin($pdo, $argv[3] ?? PlatformOperatorNotice::adminAddress());
    $pdo->beginTransaction();
    $changed = $command === 'add'
        ? $list->add($address, $admin['email'], $argv[4] ?? null)
        : $list->remove($address);
    if (!$changed) {
        $pdo->rollBack();
        fwrite(STDOUT, $address . ($command === 'add' ? " is already on the list\n" : " is not on the list\n"));
        exit(0);
    }
    $audit = new AdminAudit(
        $pdo,
        new Request('POST', '/mail-dev-recipient', [], [], '', '', ''),
        new RequestId('cli-mail-dev-recipient'),
    );
    $audit->record(
        $admin['id'],
        $admin['email'],
        $command === 'add' ? 'mail.dev_recipient_add' : 'mail.dev_recipient_remove',
        'ok',
        null,
        null,
        ['address' => $address],
    );
    $pdo->commit();
} catch (Throwable $error) {
    if (isset($pdo) && $pdo instanceof PDO && $pdo->inTransaction()) {
        $pdo->rollBack();
    }
    fwrite(STDERR, $error->getMessage() . "\n");
    exit(1);
}

fwrite(STDOUT, ($command === 'add' ? 'added ' : 'removed ') . $address . "\n");

function mailDevRecipientList(MailDevRecipients $list): void
{
    $rows = $list->all();
    if ($rows === []) {
        fwrite(STDOUT, "no addresses are on the list, so no mail leaves this computer\n");

        return;
    }
    foreach ($rows as $row) {
        fwrite(STDOUT, implode('  ', array_filter([
            $row['address'],
            'added by ' . $row['added_by'],
            $row['added_at'],
            $row['note'],
        ], static fn (string $part): bool => $part !== '')) . "\n");
    }
}

/**
 * @return array{id: string, email: string}
 */
function mailDevRecipientAdmin(PDO $pdo, mixed $email): array
{
    if (!is_string($email) || trim($email) === '') {
        throw new RuntimeException('give the admin email, or set STALL_PLATFORM_ADMIN_EMAIL');
    }
    $statement = $pdo->prepare(
        'SELECT id::text AS id, email FROM platform.admins WHERE lower(email) = lower(?)'
    );
    $statement->execute([trim($email)]);
    $row = $statement->fetch(PDO::FETCH_ASSOC);
    $id = is_array($row) ? ($row['id'] ?? null) : null;
    $stored = is_array($row) ? ($row['email'] ?? null) : null;
    if (!is_string($id) || !is_string($stored)) {
        throw new RuntimeException('that platform admin was not found');
    }

    return ['id' => $id, 'email' => $stored];
}
