<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use PDO;
use RuntimeException;

/**
 * The safety checks, kept in the database (platform.mail_refusal): a test
 * address, then the do-not-send list, then a store whose mail goes only to its
 * owner for now (the stopped mail's address and subject are kept for the
 * owner), then, outside the live site, the dev recipient list. A check that
 * cannot be read stops the mail by throwing; mail is never sent unchecked.
 */
final class DatabaseMailGate implements MailGate
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly MailSettings $settings = new MailSettings(),
    ) {
    }

    public function refusal(string $address, string $subject): ?string
    {
        $statement = $this->pdo->prepare('SELECT platform.mail_refusal(?::text, ?::boolean, ?::text)');
        $statement->execute([$address, $this->settings->production() ? 'true' : 'false', $subject]);
        $reason = $statement->fetchColumn();
        if ($reason === null) {
            return null;
        }
        if (!is_string($reason) || $reason === '') {
            throw new RuntimeException('the mail safety check could not be read');
        }

        return $reason;
    }
}
