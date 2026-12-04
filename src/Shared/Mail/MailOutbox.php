<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use InvalidArgumentException;
use PDO;
use PerfectConsign\Shared\Database\PgBool;
use PerfectConsign\Shared\Scalar\RowValue;
use RuntimeException;

final class MailOutbox
{
    public const MAILBOX_MALL = 'mall';

    public const MAILBOX_PLATFORM = 'platform';

    /** The reason a mail is closed when the receiving server refused its address. */
    public const REFUSED = 'refused by the receiving mail server, not sent';

    public function __construct(private readonly PDO $pdo)
    {
    }

    public function file(
        string $tenant,
        string $mailbox,
        string $purpose,
        string $address,
        string $subject,
        string $body,
    ): string {
        $this->assertTenant($tenant);
        $this->assertMailbox($mailbox);
        $purpose = $this->normalizedPurpose($purpose);
        $address = $this->normalizedAddress($address);
        $subject = $this->normalizedSubject($subject);
        $this->assertBody($body);
        $statement = $this->pdo->prepare(
            'SELECT platform.file_outbound_mail(?::text, ?::text, ?::text, ?::text, ?::text, ?::text)'
        );
        $statement->execute([$tenant, $mailbox, $purpose, $address, $subject, $body]);
        $id = $statement->fetchColumn();
        if (!is_string($id) || preg_match('/^[0-9a-fA-F-]{36}$/', $id) !== 1) {
            throw new RuntimeException('the mail could not be filed');
        }

        return strtolower($id);
    }

    /**
     * A sent or closed mail comes back with an empty body: the database erases
     * its words once it is finished, so a sign-in link is not kept at rest.
     *
     * @return array{
     *     id: string,
     *     tenant: string,
     *     mailbox: string,
     *     purpose: string,
     *     address: string,
     *     subject: string,
     *     body: string,
     *     sent_at: string,
     *     closed_at: string
     * }|null
     */
    public function open(string $id): ?array
    {
        if (preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/', $id) !== 1) {
            return null;
        }
        $statement = $this->pdo->prepare(
            'SELECT id::text AS id, tenant, mailbox, purpose, address, subject, body,
                    COALESCE(sent_at::text, \'\') AS sent_at,
                    COALESCE(closed_at::text, \'\') AS closed_at
             FROM platform.outbound_mail(?::uuid)'
        );
        $statement->execute([$id]);
        $row = $statement->fetch(PDO::FETCH_ASSOC);
        if (!is_array($row)) {
            return null;
        }

        return [
            'id' => RowValue::string($row['id'] ?? null),
            'tenant' => RowValue::string($row['tenant'] ?? null),
            'mailbox' => RowValue::string($row['mailbox'] ?? null),
            'purpose' => RowValue::string($row['purpose'] ?? null),
            'address' => RowValue::string($row['address'] ?? null),
            'subject' => RowValue::string($row['subject'] ?? null),
            'body' => RowValue::optionalString($row['body'] ?? null) ?? '',
            'sent_at' => RowValue::string($row['sent_at'] ?? null),
            'closed_at' => RowValue::string($row['closed_at'] ?? null),
        ];
    }

    public function markSent(string $id): void
    {
        if (preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/', $id) !== 1) {
            throw new InvalidArgumentException('the mail is missing');
        }
        $statement = $this->pdo->prepare('SELECT platform.mark_mail_sent(?::uuid)');
        $statement->execute([$id]);
    }

    /**
     * Stops trying a mail on purpose, with the plain-words reason a safety
     * check gave, or REFUSED. platform.mail_outbox stores only the reasons it lists.
     */
    public function close(string $id, string $reason): void
    {
        $this->assertId($id);
        $statement = $this->pdo->prepare('SELECT platform.close_outbound_mail(?::uuid, ?::text)');
        $statement->execute([$id, $reason]);
    }

    /**
     * Records a try that failed for a passing reason and files the next try by
     * platform.mail_rules. gave_up is true when the mail's time ran out and it
     * was closed instead; alert is true once it has been failing longer than
     * the rules allow before the platform admin is told.
     *
     * @return array{gave_up: bool, alert: bool}
     */
    public function retry(string $id, string $error): array
    {
        $this->assertId($id);
        $statement = $this->pdo->prepare(
            'SELECT gave_up, alert FROM platform.retry_outbound_mail(?::uuid, ?::text)'
        );
        $statement->execute([$id, $error]);
        $row = $statement->fetch(PDO::FETCH_ASSOC);
        if (!is_array($row)) {
            throw new RuntimeException('the next try could not be filed');
        }

        return [
            'gave_up' => PgBool::read($row['gave_up'] ?? false),
            'alert' => PgBool::read($row['alert'] ?? false),
        ];
    }

    /**
     * Puts an address the receiving server refused on the do-not-send list.
     */
    public function suppress(string $address, string $source): void
    {
        $statement = $this->pdo->prepare('SELECT platform.suppress_mail_address(?::text, ?::text, ?::text)');
        $statement->execute([$address, 'bounce', $source]);
    }

    private function assertId(string $id): void
    {
        if (preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/', $id) !== 1) {
            throw new InvalidArgumentException('the mail is missing');
        }
    }

    private function assertTenant(string $tenant): void
    {
        if (preg_match('/^[a-z][a-z0-9-]{0,62}$/', $tenant) !== 1) {
            throw new InvalidArgumentException('the mall is not a mall');
        }
    }

    private function assertMailbox(string $mailbox): void
    {
        if ($mailbox !== self::MAILBOX_MALL && $mailbox !== self::MAILBOX_PLATFORM) {
            throw new InvalidArgumentException('the mailbox is not a mailbox');
        }
    }

    private function normalizedPurpose(string $purpose): string
    {
        $purpose = trim($purpose);
        if ($purpose === '' || strlen($purpose) > 64) {
            throw new InvalidArgumentException('the mail purpose is missing');
        }

        return $purpose;
    }

    private function normalizedAddress(string $address): string
    {
        $address = strtolower(trim($address));
        if (!MailAddress::deliverable($address)) {
            throw new InvalidArgumentException('that email is not an email address');
        }

        return $address;
    }

    private function normalizedSubject(string $subject): string
    {
        $subject = trim($subject);
        if ($subject === '' || strlen($subject) > 200 || str_contains($subject, "\n") || str_contains($subject, "\r")) {
            throw new InvalidArgumentException('the subject is missing');
        }

        return $subject;
    }

    private function assertBody(string $body): void
    {
        if ($body === '' || strlen($body) > 20000) {
            throw new InvalidArgumentException('the message is missing');
        }
    }
}
