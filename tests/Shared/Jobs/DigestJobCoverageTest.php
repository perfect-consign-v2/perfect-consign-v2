<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Jobs;

use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Jobs\DigestJob;
use PerfectConsign\Shared\Mail\MailBounce;
use PerfectConsign\Shared\Mail\MailProgress;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Tests\Support\ScriptPdo;
use PHPUnit\Framework\TestCase;
use Psr\Log\NullLogger;
use RuntimeException;

final class DigestJobCoverageTest extends TestCase
{
    public function testDigestSkipsBlankSentAndUnearnedLettersThenSendsTheRest(): void
    {
        $previous = getenv('PC2_MAIL_FILE');
        $file = tempnam(sys_get_temp_dir(), 'pc-digest-');
        if ($file === false) {
            self::fail('the mail file could not be created');
        }
        putenv('PC2_MAIL_FILE=' . $file);
        $pdo = $this->vendors([
            ['id' => 'v-blank', 'email' => null, 'name' => 'Blank'],
            ['id' => 'v-sent', 'email' => 'sent@example.test', 'name' => 'Sent'],
            ['id' => 'v-low', 'email' => 'low@example.test', 'name' => 'Low'],
            ['id' => 'v-go', 'email' => 'go@example.test', 'name' => 'Go'],
        ]);
        $pdo->pushPrepare('SELECT 1 AS sent', [['sent' => '1']]);
        $pdo->pushPrepare('SELECT 1 AS sent', []);
        $pdo->pushPrepare('payout_quote', [$this->quote(0, -5)]);
        $pdo->pushPrepare('SELECT 1 AS sent', []);
        $pdo->pushPrepare('payout_quote', [$this->quote(2500, 10)]);
        try {
            $this->job($pdo)->digest('mall', '2026-11-08');
            $body = file_get_contents($file);
            self::assertIsString($body);
            self::assertStringContainsString('To: go@example.test', $body);
            self::assertStringNotContainsString('low@example.test', $body);
        } finally {
            $this->restoreMail($previous);
            if (is_file($file)) {
                unlink($file);
            }
        }
    }

    public function testAFailedReminderLeavesTheLetterWaiting(): void
    {
        $previous = getenv('PC2_MAIL_FILE');
        putenv('PC2_MAIL_FILE');
        $pdo = $this->vendors([
            ['id' => 'v-zero', 'email' => 'zero@example.test', 'name' => 'Zero'],
            ['id' => 'v-due', 'email' => 'due@example.test', 'name' => 'Due'],
        ]);
        $pdo->pushPrepare('SELECT 1 AS sent', []);
        $pdo->pushPrepare('payout_quote', [$this->quote(0, 0)]);
        $pdo->pushPrepare('SELECT 1 AS sent', []);
        $pdo->pushPrepare('payout_quote', [$this->quote(0, 1500)]);
        try {
            $this->expectException(RuntimeException::class);
            $this->expectExceptionMessage('a letter is still waiting to be sent');
            $this->job($pdo)->remind('mall', '2026-11-08');
        } finally {
            $this->restoreMail($previous);
        }
    }

    public function testDigestSendsNothingWhenTheSundayLetterIsOff(): void
    {
        $previous = getenv('PC2_MAIL_FILE');
        $file = tempnam(sys_get_temp_dir(), 'pc-digest-');
        if ($file === false) {
            self::fail('the mail file could not be created');
        }
        putenv('PC2_MAIL_FILE=' . $file);
        $pdo = new ScriptPdo();
        $pdo->onQuery('vendor_weekly_mail_enabled', [['vendor_weekly_mail_enabled' => false]]);
        $pdo->onQuery('FROM vendors', [[
            'id' => 'v-go',
            'email' => 'go@example.test',
            'name' => 'Go',
        ]]);
        try {
            $this->job($pdo)->digest('mall', '2026-11-08');
            $body = file_get_contents($file);
            self::assertIsString($body);
            self::assertSame('', $body);
        } finally {
            $this->restoreMail($previous);
            if (is_file($file)) {
                unlink($file);
            }
        }
    }

    public function testDigestRefusesWhenTheMallRowIsMissing(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('the store settings row is missing');
        $this->job(new ScriptPdo())->digest('mall', '2026-11-08');
    }

    /**
     * @param list<array{id: string, email: string|null, name: string}> $vendors
     */
    private function vendors(array $vendors): ScriptPdo
    {
        $pdo = new ScriptPdo();
        $pdo->onQuery('vendor_weekly_mail_enabled', [['vendor_weekly_mail_enabled' => true]]);
        $pdo->onQuery('FROM vendors', $vendors);
        $pdo->onPrepare('payout_window(', [['sales_from' => '2026-10-01', 'sales_to' => '2026-10-31', 'rent_from' => '2026-11-01']]);
        $pdo->onQuery('store_mail_name', [['name' => 'Gap Mall', 'email' => 'desk@gap-mall.test', 'phone' => null]]);

        return $pdo;
    }

    /**
     * One payout_quote row: the database owns the letter's payable and rent.
     *
     * @return array<string, int|bool>
     */
    private function quote(int $payable, int $rent): array
    {
        return [
            'payable' => $payable,
            'rent' => $rent,
            'check_amount' => 0,
            'owe_amount' => 0,
            'settled_minor' => 0,
            'rent_from_sales' => false,
        ];
    }

    private function job(ScriptPdo $pdo): DigestJob
    {
        $logger = new NullLogger();

        return new DigestJob(
            $pdo,
            new OutboundMail($logger, new \PerfectConsign\Tests\Support\OpenMailGate()),
            new MailBounce(new Statements($pdo)),
            $logger,
            new MailProgress(),
        );
    }

    private function restoreMail(mixed $previous): void
    {
        if (is_string($previous) && $previous !== '') {
            putenv('PC2_MAIL_FILE=' . $previous);

            return;
        }
        putenv('PC2_MAIL_FILE');
    }
}
