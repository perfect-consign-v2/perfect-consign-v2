<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Jobs;

use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Ledger\Money;
use PerfectConsign\Feature\Mall\ReceiptMailSettings;
use PerfectConsign\Shared\Mail\MailAttempt;
use PerfectConsign\Shared\Mail\MailFallback;
use PerfectConsign\Shared\Mail\MailDeliveryFailed;
use PerfectConsign\Shared\Mail\MailBounce;
use PerfectConsign\Shared\Mail\MailProgress;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Scalar\RowValue;
use Psr\Log\LoggerInterface;

final class SaleNoticeJob
{
    public function __construct(
        private readonly Statements $statements,
        private readonly OutboundMail $mail,
        private readonly MailBounce $bounce,
        private readonly LoggerInterface $logger,
        private readonly MailProgress $progress,
    ) {
    }

    public function notice(string $tenant, string $date): void
    {
        if (preg_match('/^\d{4}-\d{2}-\d{2}$/', $date) !== 1) {
            return;
        }
        $letters = $this->letters($date);
        if ($letters === []) {
            return;
        }
        $this->deliver($tenant, $date, $letters);
    }

    /**
     * @return array<string, array{name: string, lines: list<string>}>
     */
    private function letters(string $date): array
    {
        $rows = $this->statements->bound(
            "SELECT stall_party_primary_email(vendor.party_id) AS email, vendor.name, item.code,
                    (sale.price_minor * sale.quantity - sale.discount_minor - sale.store_discount_minor) AS net_minor
             FROM journals AS journal
             JOIN sale_lines AS sale ON sale.journal_id = journal.id
             JOIN items AS item ON item.id = sale.item_id
             JOIN vendors AS vendor ON vendor.id = item.vendor_id
             WHERE journal.source_type = 'sale'
               AND NOT journal.is_reversal
               AND journal.posting_date = ?::date
               AND stall_party_primary_email(vendor.party_id) IS NOT NULL
               AND stall_party_primary_email(vendor.party_id) <> ''
               AND NOT vendor.email_bounced",
            [$date]
        );
        /** @var array<string, array{name: string, lines: list<string>}> $letters */
        $letters = [];
        foreach ($rows as $row) {
            $email = RowValue::optionalString($row['email'] ?? null);
            if ($email === null) {
                continue;
            }
            if (!isset($letters[$email])) {
                $letters[$email] = ['name' => RowValue::string($row['name'] ?? null), 'lines' => []];
            }
            $letters[$email]['lines'][] = RowValue::string($row['code'] ?? null) . ' ' . Money::format(RowValue::integer($row['net_minor'] ?? null));
        }

        return $letters;
    }

    /**
     * @param array<string, array{name: string, lines: list<string>}> $letters
     */
    private function deliver(string $tenant, string $date, array $letters): void
    {
        $sender = (new ReceiptMailSettings($this->statements))->sender();
        $fallback = new MailFallback($this->statements, $this->logger);
        $waiting = false;
        foreach ($letters as $email => $letter) {
            if (!is_string($email) || $this->progress->sent($this->statements, 'sale-notice', $date, $email)) {
                continue;
            }
            $body = $letter['name'] . "\n" . implode("\n", $letter['lines']);
            try {
                try {
                    MailAttempt::send($this->mail, $this->bounce, $this->logger, $email, 'Sold today', $body, $sender);
                } catch (\RuntimeException $failed) {
                    $fallback->afterFailure($failed, $tenant, $email, 'Sold today', $body, 'sale-notice');
                }
            } catch (\RuntimeException $failed) {
                $this->logger->error('a letter is still waiting', MailDeliveryFailed::context($failed, [
                    'email' => $email,
                    'error' => $failed->getMessage(),
                ]));
                $waiting = true;
                continue;
            }
            $this->progress->record($this->statements, 'sale-notice', $date, $email);
        }
        if ($waiting) {
            throw new \RuntimeException('a letter is still waiting to be sent');
        }
    }
}
