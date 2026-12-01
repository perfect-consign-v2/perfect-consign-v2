<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Jobs;

use PDO;
use PerfectConsign\Feature\Mall\ReceiptMailSettings;
use PerfectConsign\Feature\Payout\VendorQuote;
use PerfectConsign\Feature\Vendor\VendorLetter;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Mail\MailAttempt;
use PerfectConsign\Shared\Mail\MailBounce;
use PerfectConsign\Shared\Mail\MailDeliveryFailed;
use PerfectConsign\Shared\Mail\MailFallback;
use PerfectConsign\Shared\Mail\MailProgress;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\SenderIdentity;
use PerfectConsign\Shared\Scalar\RowValue;
use Psr\Log\LoggerInterface;

/**
 * The weekly digest and the rent reminder, one letter per consignor, sent
 * under the store's name. A letter whose first try fails for a passing reason
 * is filed for the outbox worker to try again (MailFallback) and counts as
 * handed over; a letter that could not even be filed keeps the job waiting.
 */
final class DigestLetters
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly OutboundMail $mail,
        private readonly MailBounce $bounce,
        private readonly LoggerInterface $logger,
        private readonly MailProgress $progress,
        private readonly string $slug,
    ) {
    }

    public function send(string $kind, string $date, string $subject, int $minimumRent): void
    {
        $statements = new Statements($this->pdo);
        // Payable and rent are the database's payout quote, never a second sum here.
        $quotes = new VendorQuote($this->pdo, $statements);
        $sender = (new ReceiptMailSettings($statements))->sender();
        $waiting = false;
        foreach ($this->vendors($statements) as $vendor) {
            $email = RowValue::optionalString($vendor['email'] ?? null);
            if ($email === null || $this->progress->sent($statements, $kind, $date, $email)) {
                continue;
            }
            $numbers = $quotes->active(RowValue::string($vendor['id'] ?? null), $date);
            if ($numbers['rent'] < $minimumRent) {
                continue;
            }
            $body = VendorLetter::body(RowValue::string($vendor['name'] ?? null), $numbers['payable'], $numbers['rent']);
            if (!$this->deliver($statements, $kind, $date, $email, $subject, $body, $sender)) {
                $waiting = true;
            }
        }
        if ($waiting) {
            throw new \RuntimeException('a letter is still waiting to be sent');
        }
    }

    /**
     * @return list<array<string, mixed>>
     */
    private function vendors(Statements $statements): array
    {
        return $statements->rows(
            "SELECT vendor.id, stall_party_primary_email(vendor.party_id) AS email, vendor.name
             FROM vendors AS vendor
             WHERE vendor.active = true
               AND stall_party_primary_email(vendor.party_id) IS NOT NULL
               AND stall_party_primary_email(vendor.party_id) <> ''
               AND NOT vendor.email_bounced"
        );
    }

    private function deliver(
        Statements $statements,
        string $kind,
        string $date,
        string $email,
        string $subject,
        string $body,
        SenderIdentity $sender,
    ): bool {
        try {
            try {
                MailAttempt::send($this->mail, $this->bounce, $this->logger, $email, $subject, $body, $sender);
            } catch (\RuntimeException $failed) {
                (new MailFallback($statements, $this->logger))->afterFailure($failed, $this->slug, $email, $subject, $body, $kind);
            }
        } catch (\RuntimeException $failed) {
            $this->logger->error('a letter is still waiting', MailDeliveryFailed::context($failed, [
                'email' => $email,
                'error' => $failed->getMessage(),
            ]));

            return false;
        }
        $this->progress->record($statements, $kind, $date, $email);

        return true;
    }
}
