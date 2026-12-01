<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use InvalidArgumentException;
use PDO;
use PerfectConsign\Shared\Database\PgBool;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * The real addresses mail may reach outside the live site
 * (platform.mail_dev_recipients). Only the database owner writes the list:
 * platform setup adds the platform admin address, and
 * bin/mail-dev-recipient.php adds and removes the rest. The live site
 * ignores the list.
 */
final class MailDevRecipients
{
    public const SETUP = 'platform setup';

    public function __construct(private readonly PDO $pdo)
    {
    }

    /**
     * Adds STALL_PLATFORM_ADMIN_EMAIL, so the owner never has to type it. Null
     * when it is not set, is a test address, or is already on the list.
     */
    public function seedPlatformAdmin(): ?string
    {
        $address = PlatformOperatorNotice::adminAddress();
        if ($address === null || !MailAddress::deliverable($address) || $this->reserved($address)) {
            return null;
        }

        return $this->insert($address, self::SETUP, 'the platform admin address') ? $address : null;
    }

    /**
     * False when the address is already on the list. Throws when it is not an
     * address mail can go to, or is a test address that never gets mail.
     */
    public function add(string $address, string $addedBy, ?string $note): bool
    {
        $address = $this->normalized($address);
        if ($this->reserved($address)) {
            throw new InvalidArgumentException('that is a test address, which never gets mail');
        }
        $note = $note === null ? null : trim($note);

        return $this->insert($address, $addedBy, $note === '' ? null : $note);
    }

    /**
     * False when the address was not on the list.
     */
    public function remove(string $address): bool
    {
        $statement = $this->pdo->prepare('DELETE FROM platform.mail_dev_recipients WHERE address = ?');
        $statement->execute([$this->normalized($address)]);

        return $statement->rowCount() === 1;
    }

    /**
     * @return list<array{address: string, added_by: string, added_at: string, note: string}>
     */
    public function all(): array
    {
        $statement = $this->pdo->query(
            "SELECT address, added_by, added_at::text AS added_at, COALESCE(note, '') AS note
             FROM platform.mail_dev_recipients
             ORDER BY address"
        );
        if ($statement === false) {
            throw new \RuntimeException('the dev recipient list could not be read');
        }
        $rows = [];
        while (($row = $statement->fetch(PDO::FETCH_ASSOC)) !== false) {
            if (!is_array($row)) {
                continue;
            }
            $rows[] = [
                'address' => RowValue::string($row['address'] ?? null),
                'added_by' => RowValue::string($row['added_by'] ?? null),
                'added_at' => RowValue::string($row['added_at'] ?? null),
                'note' => RowValue::string($row['note'] ?? null),
            ];
        }

        return $rows;
    }

    public function normalized(string $address): string
    {
        $address = strtolower(trim($address));
        if (!MailAddress::deliverable($address)) {
            throw new InvalidArgumentException('that is not an email address mail can go to');
        }

        return $address;
    }

    private function reserved(string $address): bool
    {
        $statement = $this->pdo->prepare('SELECT platform.mail_address_reserved(?::text)');
        $statement->execute([$address]);

        return PgBool::read($statement->fetchColumn());
    }

    private function insert(string $address, string $addedBy, ?string $note): bool
    {
        $statement = $this->pdo->prepare(
            'INSERT INTO platform.mail_dev_recipients (address, added_by, note)
             VALUES (?, ?, ?)
             ON CONFLICT (address) DO NOTHING'
        );
        $statement->execute([$address, $addedBy, $note]);

        return $statement->rowCount() === 1;
    }
}
