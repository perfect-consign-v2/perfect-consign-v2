<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Integration\Jobs;

use PDO;
use PerfectConsign\Shared\Jobs\OutboundMailJob;
use PerfectConsign\Shared\Mail\DatabaseMailGate;
use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\MailDeliveryFailed;
use PerfectConsign\Shared\Mail\MailGate;
use PerfectConsign\Shared\Mail\MailOutbox;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\PlatformMailbox;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PerfectConsign\Tests\Support\OpenMailGate;
use PerfectConsign\Tests\Support\PlatformOwner;
use PerfectConsign\Tests\Support\TestEnv;
use PHPUnit\Framework\TestCase;
use Psr\Log\NullLogger;

/**
 * The outbox job as the worker runs it, against the real platform functions:
 * a stopped mail is closed with its reason, a passing failure files the next
 * try by platform.mail_rules, and a refused address goes on the do-not-send
 * list and is closed.
 */
final class OutboundMailRetryTest extends TestCase
{
    private const PURPOSE = 'outbound retry test';

    protected function setUp(): void
    {
        $this->clean();
    }

    protected function tearDown(): void
    {
        $this->clean();
    }

    public function testATestAddressIsClosedWithItsReasonAndNeverSent(): void
    {
        $file = tempnam(sys_get_temp_dir(), 'pc-held-');
        self::assertIsString($file);
        try {
            $id = $this->file('ops@held.test');
            TestEnv::with(['STALL_MAIL_TRANSPORT' => 'file', 'STALL_MAIL_FILE' => $file], function () use ($id): void {
                $this->job(new DatabaseMailGate($this->worker()), null)->send($id);
            });
            $row = $this->row($id);
            self::assertNull($row['sent_at']);
            self::assertSame('test address, not sent', $row['closed_reason']);
            self::assertStringContainsString("Not sent: test address, not sent\nTo: ops@held.test\n", (string) file_get_contents($file));
        } finally {
            unlink($file);
        }
    }

    public function testAPassingFailureFilesTheNextTryAndLeavesTheMailOpen(): void
    {
        $id = $this->file('ops@retry.test');
        $this->job(new OpenMailGate(), static function (): void {
            throw new \RuntimeException('smtp send failed');
        })->send($id);

        $row = $this->row($id);
        self::assertNull($row['sent_at']);
        self::assertNull($row['closed_reason']);
        self::assertSame(1, (int) $row['tries']);
        self::assertSame('smtp send failed', $row['last_error']);
        $next = PlatformOwner::pdo()->prepare(
            "SELECT run_at > clock_timestamp() AS later FROM platform.jobs
             WHERE kind = 'outbound-mail' AND payload ->> 'mail' = ? AND payload ->> 'try' = '1'"
        );
        $next->execute([$id]);
        self::assertTrue((bool) $next->fetchColumn());
    }

    public function testARefusedAddressGoesOnTheDoNotSendListAndIsClosed(): void
    {
        $id = $this->file('gone@refused.test');
        $this->job(new OpenMailGate(), static function (): void {
            throw new MailDeliveryFailed(550, 'rcpt', 'no such user');
        })->send($id);

        $row = $this->row($id);
        self::assertNull($row['sent_at']);
        self::assertSame(MailOutbox::REFUSED, $row['closed_reason']);
        $listed = PlatformOwner::pdo()->prepare(
            "SELECT reason FROM platform.mail_suppressions WHERE address = 'gone@refused.test'"
        );
        $listed->execute();
        self::assertSame('bounce', $listed->fetchColumn());
    }

    public function testASentOrClosedMailIsLeftAlone(): void
    {
        $id = $this->file('ops@closed.test');
        $close = PlatformOwner::pdo()->prepare('SELECT platform.close_outbound_mail(?::uuid, ?)');
        $close->execute([$id, 'test address, not sent']);
        $this->job(new OpenMailGate(), static function (): void {
            self::fail('a closed mail was sent again');
        })->send($id);

        self::assertSame('test address, not sent', $this->row($id)['closed_reason']);
    }

    private function job(MailGate $gate, ?\Closure $delivery): OutboundMailJob
    {
        $logger = new NullLogger();
        $mail = new OutboundMail($logger, $gate);
        if ($delivery !== null) {
            $mail->useDelivery($delivery);
        }
        $notices = new PlatformOperatorNotice($logger);

        return new OutboundMailJob(
            new MailOutbox($this->worker()),
            $this->createStub(LetterMailbox::class),
            new PlatformMailbox($mail, $notices),
            $notices,
        );
    }

    private function file(string $address): string
    {
        $statement = PlatformOwner::pdo()->prepare(
            "SELECT platform.file_outbound_mail('platform', 'platform', ?, ?, 'Hello', 'Body')::text"
        );
        $statement->execute([self::PURPOSE, $address]);
        $id = $statement->fetchColumn();
        self::assertIsString($id);

        return $id;
    }

    /**
     * @return array<string, mixed>
     */
    private function row(string $id): array
    {
        $statement = PlatformOwner::pdo()->prepare(
            'SELECT sent_at, closed_reason, tries, last_error FROM platform.mail_outbox WHERE id = ?::uuid'
        );
        $statement->execute([$id]);
        $row = $statement->fetch(PDO::FETCH_ASSOC);
        self::assertIsArray($row);

        return $row;
    }

    private function worker(): PDO
    {
        $password = getenv('STALL_WORKER_PASSWORD');
        if (!is_string($password) || $password === '') {
            self::markTestSkipped('STALL_WORKER_PASSWORD is not set');
        }

        return new PDO(
            'pgsql:host=' . (string) getenv('STALL_DB_HOST') . ';port=' . (string) getenv('STALL_DB_PORT') . ';dbname=' . (string) getenv('STALL_DB_NAME'),
            'stall_worker',
            $password,
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
        );
    }

    private function clean(): void
    {
        $pdo = PlatformOwner::pdo();
        $pdo->exec(
            "DELETE FROM platform.jobs WHERE kind = 'outbound-mail' AND payload ->> 'mail' IN (
                SELECT id::text FROM platform.mail_outbox WHERE purpose = '" . self::PURPOSE . "'
            )"
        );
        $pdo->exec("DELETE FROM platform.mail_outbox WHERE purpose = '" . self::PURPOSE . "'");
        $pdo->exec("DELETE FROM platform.mail_suppressions WHERE address = 'gone@refused.test'");
    }
}
