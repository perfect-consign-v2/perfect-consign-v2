<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Jobs;

use PDO;
use PerfectConsign\Shared\Database\PgBool;
use PerfectConsign\Shared\Mail\MailOutbox;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PerfectConsign\Shared\Scalar\RowValue;

final class JobAttention
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly OutboundMail $mail,
        private readonly PlatformOperatorNotice $notices,
    ) {
    }

    public function siteReady(): bool
    {
        return $this->mail->configured();
    }

    /**
     * The transport STALL_MAIL_TRANSPORT picks (smtp or file), or '' when mail is not set up.
     */
    public function transportName(): string
    {
        return $this->mail->configured() ? (string) $this->mail->transportName() : '';
    }

    /**
     * @return list<array{
     *     id: string,
     *     tenant: string,
     *     kind: string,
     *     run_at: string,
     *     finished_at: string,
     *     attempts: int,
     *     error: string,
     *     subject: string,
     *     recipients: string,
     *     transport: string,
     *     due: bool
     * }>
     */
    public function open(): array
    {
        return $this->load('open');
    }

    /**
     * @return list<array{
     *     id: string,
     *     tenant: string,
     *     kind: string,
     *     run_at: string,
     *     finished_at: string,
     *     attempts: int,
     *     error: string,
     *     subject: string,
     *     recipients: string,
     *     transport: string,
     *     due: bool
     * }>
     */
    public function givenUp(): array
    {
        return $this->load('given_up');
    }

    public function report(): void
    {
        $this->notice('overdue', 'overdue_noticed_at', 'Perfect Consign: jobs are overdue');
        $this->notice('abandoned', 'abandoned_noticed_at', 'Perfect Consign: jobs were given up');
    }

    /**
     * @param 'overdue_noticed_at'|'abandoned_noticed_at' $column
     */
    private function notice(string $bucket, string $column, string $subject): void
    {
        $rows = $this->load($bucket);
        if ($rows === []) {
            return;
        }
        if (!$this->notices->reportJobs($subject, $this->body($rows))) {
            return;
        }
        foreach ($rows as $row) {
            $this->stamp($column, $row['id']);
        }
    }

    /**
     * @param list<array{
     *     id: string,
     *     tenant: string,
     *     kind: string,
     *     run_at: string,
     *     finished_at: string,
     *     attempts: int,
     *     error: string,
     *     subject: string,
     *     recipients: string,
     *     transport: string,
     *     due: bool
     * }> $rows
     */
    private function body(array $rows): string
    {
        $blocks = [];
        foreach ($rows as $row) {
            $lines = [
                $row['tenant'] . ' ' . $row['kind'],
                'Subject: ' . $row['subject'],
                'To: ' . $row['recipients'],
                'Transport: ' . $row['transport'],
                'Error: ' . $row['error'],
                'Due: ' . $row['run_at'],
            ];
            $blocks[] = implode("\n", $lines);
        }

        return implode("\n\n", $blocks) . "\n";
    }

    /**
     * @param 'overdue_noticed_at'|'abandoned_noticed_at' $column
     */
    private function stamp(string $column, string $id): void
    {
        if (preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/', $id) !== 1) {
            return;
        }
        $sql = match ($column) {
            'overdue_noticed_at' => 'UPDATE platform.jobs SET overdue_noticed_at = clock_timestamp() WHERE id = ?::uuid AND overdue_noticed_at IS NULL',
            'abandoned_noticed_at' => 'UPDATE platform.jobs SET abandoned_noticed_at = clock_timestamp() WHERE id = ?::uuid AND abandoned_noticed_at IS NULL',
        };
        $statement = $this->pdo->prepare($sql);
        $statement->execute([$id]);
    }

    /**
     * @return list<array{
     *     id: string,
     *     tenant: string,
     *     kind: string,
     *     run_at: string,
     *     finished_at: string,
     *     attempts: int,
     *     error: string,
     *     subject: string,
     *     recipients: string,
     *     transport: string,
     *     due: bool
     * }>
     */
    private function load(string $bucket): array
    {
        $statement = $this->pdo->prepare('SELECT * FROM platform.job_attention(?)');
        $statement->execute([$bucket]);
        $rows = [];
        while ($row = $statement->fetch(PDO::FETCH_ASSOC)) {
            if (!is_array($row)) {
                continue;
            }
            $rows[] = $this->row($row);
        }

        return $rows;
    }

    /**
     * @param array<string, mixed> $row
     * @return array{
     *     id: string,
     *     tenant: string,
     *     kind: string,
     *     run_at: string,
     *     finished_at: string,
     *     attempts: int,
     *     error: string,
     *     subject: string,
     *     recipients: string,
     *     transport: string,
     *     due: bool
     * }
     */
    private function row(array $row): array
    {
        $subject = RowValue::string($row['subject'] ?? null);
        if ($subject === '') {
            $subject = RowValue::string($row['payload_date'] ?? null);
        }
        $kind = RowValue::string($row['kind'] ?? null);
        $mailbox = RowValue::string($row['mailbox'] ?? null);

        return [
            'id' => RowValue::string($row['id'] ?? null),
            'tenant' => RowValue::string($row['tenant'] ?? null),
            'kind' => $kind,
            'run_at' => RowValue::string($row['run_at'] ?? null),
            'finished_at' => RowValue::string($row['finished_at'] ?? null),
            'attempts' => RowValue::integer($row['attempts'] ?? 0),
            'error' => RowValue::string($row['error'] ?? null),
            'subject' => $subject,
            'recipients' => RowValue::string($row['recipients'] ?? null),
            'transport' => $this->label($kind, $mailbox),
            'due' => PgBool::read($row['due'] ?? false),
        ];
    }

    /**
     * Every mail job, the platform's and each store's, leaves through the one
     * platform transport.
     */
    private function label(string $kind, string $mailbox): string
    {
        $sends = in_array($kind, ['sale-notice', 'vendor-digest', 'rent-reminder', 'vendor-letter'], true)
            || ($kind === 'outbound-mail' && in_array($mailbox, [MailOutbox::MAILBOX_PLATFORM, MailOutbox::MAILBOX_MALL], true));

        return $sends ? $this->siteLabel() : '';
    }

    private function siteLabel(): string
    {
        $name = $this->transportName();

        return $name !== '' ? 'platform mail (' . $name . ')' : 'platform mail is not set up';
    }
}
