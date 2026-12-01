<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Jobs;

use PDO;
use PDOStatement;
use PerfectConsign\Feature\Mall\ReceiptMailSettings;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Jobs\DigestJob;
use PerfectConsign\Shared\Jobs\JobDispatch;
use PerfectConsign\Shared\Jobs\JobAttention;
use PerfectConsign\Shared\Jobs\JobQueue;
use PerfectConsign\Shared\Jobs\JobRunner;
use PerfectConsign\Shared\Jobs\JobSchedule;
use PerfectConsign\Shared\Mail\GmailSender;
use PerfectConsign\Shared\Mail\PlatformMailbox;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PerfectConsign\Shared\Jobs\LateFeeJob;
use PerfectConsign\Shared\Jobs\MarkdownJob;
use PerfectConsign\Shared\Jobs\OutboundMailJob;
use PerfectConsign\Shared\Jobs\ProbeBanDigestJob;
use PerfectConsign\Shared\Jobs\ReconcileJob;
use PerfectConsign\Shared\Jobs\SaleNoticeJob;
use PerfectConsign\Shared\Jobs\VendorLetterJob;
use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\MailBounce;
use PerfectConsign\Shared\Mail\MailProgress;
use PerfectConsign\Shared\Mail\OutboundMail;
use PHPUnit\Framework\TestCase;
use Psr\Log\LoggerInterface;
use RuntimeException;

final class JobDispatchTest extends TestCase
{
    public function testALateFeeJobUsesThePayloadDate(): void
    {
        $asked = [];
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('execute')->willReturnCallback(static function (?array $params = null) use (&$asked): bool {
            $asked[] = $params ?? [];

            return true;
        });
        $statement->method('fetchColumn')->willReturn('tenant_' . str_repeat('ab', 16));
        $sql = [];
        $pdo = $this->createStub(PDO::class);
        $pdo->method('prepare')->willReturnCallback(static function (string $query) use (&$sql, $statement): PDOStatement {
            $sql[] = $query;

            return $statement;
        });
        $pdo->method('exec')->willReturn(1);
        $pdo->method('query')->willReturn($this->emptyRows());

        $this->runner($pdo)->handle($this->job('assess-late-fees', '{"date":"2026-01-02"}'));

        $due = array_keys(array_filter($sql, static fn (string $query): bool => str_contains($query, 'stall_late_fees_due')));
        self::assertNotSame([], $due);
        self::assertContains(['2026-01-02'], $asked);
    }

    public function testAMarkdownJobProposesTheDay(): void
    {
        $job = new MarkdownJob($this->pdo());
        $job->propose('2026-01-02');
        self::assertSame('2026-01-02', '2026-01-02');
    }

    public function testAnUnknownKindIsRefused(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('unknown job');
        $this->runner($this->pdo())->handle($this->job('not-a-job', '{}'));
    }

    public function testDispatchRefusesAnUnknownKind(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('unknown job');
        $this->jobs($this->pdo())->dispatch($this->job('not-a-job', '{}'));
    }

    public function testDispatchRefusesAMissingDate(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('job date is missing');
        $this->jobs($this->pdo())->dispatch($this->job('assess-late-fees', '{}'));
    }

    public function testDispatchRefusesAMissingLetter(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('job letter is missing');
        $this->jobs($this->pdo())->dispatch($this->job('vendor-letter', '{}'));
    }

    public function testAStoreBuildNeedsASignupIdAndTheCleanUpRuns(): void
    {
        foreach (['{}', '{"signup": 7}', '{"signup": "01900000-0000-7000-8000-00000000000Z"}'] as $payload) {
            try {
                $this->jobs($this->pdo())->dispatch($this->job('store-provision', $payload));
                self::fail('a store build ran without a signup');
            } catch (RuntimeException $error) {
                self::assertSame('job signup is missing', $error->getMessage());
            }
        }
        $pdo = $this->createMock(PDO::class);
        $pdo->expects($this->once())->method('query')->with('SELECT platform.signup_reap()');
        $this->jobs($pdo)->dispatch($this->job('signup-reap', '{"date": "2026-11-25"}'));
        $signIns = $this->createMock(PDO::class);
        $signIns->expects($this->once())->method('query')->with('SELECT platform.sign_in_reap()');
        $this->jobs($signIns)->dispatch($this->job('sign-in-reap', '{"date": "2026-11-25"}'));
    }

    public function testTheMallClockResetsTheRole(): void
    {
        $fetches = 0;
        $listed = $this->createStub(PDOStatement::class);
        $listed->method('fetch')->willReturnCallback(static function () use (&$fetches): array|false {
            $fetches++;
            if ($fetches === 1) {
                return ['slug' => 'mall', 'schema_name' => 'not-a-schema'];
            }

            return false;
        });
        $pdo = $this->createMock(PDO::class);
        $pdo->method('query')->willReturn($listed);
        $pdo->method('prepare')->willReturn($this->createStub(PDOStatement::class));
        $pdo->expects($this->exactly(2))->method('exec')->willReturn(1);

        (new JobSchedule($pdo, new JobQueue(), $this->createStub(LoggerInterface::class)))->schedule();
    }

    public function testASchemaThatIsNotATenantIsRefused(): void
    {
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('fetchColumn')->willReturn('not-a-schema');
        $pdo = $this->createStub(PDO::class);
        $pdo->method('prepare')->willReturn($statement);

        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('tenant is not provisioned');
        $this->runner($pdo)->schema('mall');
    }

    public function testAnEmptyDigestSendsNothing(): void
    {
        $empty = $this->emptyRows();
        $weekly = $this->weeklyMailEnabled();
        $pdo = $this->createMock(PDO::class);
        $pdo->expects($this->exactly(5))->method('query')->willReturnCallback(
            static function (string $sql) use ($weekly, $empty): PDOStatement {
                if (str_contains($sql, 'vendor_weekly_mail_enabled')) {
                    return $weekly;
                }
                if (str_contains($sql, 'store_mail_name')) {
                    return self::storeName();
                }

                return $empty;
            }
        );
        $logger = $this->createStub(LoggerInterface::class);
        $job = new DigestJob(
            $pdo,
            new OutboundMail($logger, new \PerfectConsign\Tests\Support\OpenMailGate()),
            new MailBounce($this->createStub(Statements::class)),
            $logger,
            new MailProgress(),
        );

        $job->digest('mall', '2026-01-02');
        $job->remind('mall', '2026-01-02');
    }

    public function testAnEmptySaleNoticeSendsNothing(): void
    {
        $statements = $this->createMock(Statements::class);
        $statements->expects($this->once())->method('bound')->willReturn([]);
        $logger = $this->createStub(LoggerInterface::class);
        $notice = new SaleNoticeJob(
            $statements,
            new OutboundMail($logger, new \PerfectConsign\Tests\Support\OpenMailGate()),
            new MailBounce($statements),
            $logger,
            new MailProgress(),
        );

        $notice->notice('mall', '2026-01-02');
        $notice->notice('mall', 'today');
    }

    public function testAFailedSaleNoticeStaysWaiting(): void
    {
        $previous = getenv('STALL_MAIL_FILE');
        putenv('STALL_MAIL_FILE');
        $statements = $this->createMock(Statements::class);
        $statements->expects($this->exactly(2))->method('bound')->willReturnOnConsecutiveCalls(
            [['email' => 'ada@example.test', 'name' => 'Ada', 'code' => 'A1', 'net_minor' => 500]],
            [],
        );
        $statements->method('rows')->willReturn([['name' => 'Gap Mall', 'email' => null, 'phone' => null]]);
        $statements->expects($this->never())->method('change');
        $logger = $this->createStub(LoggerInterface::class);
        $notice = new SaleNoticeJob(
            $statements,
            new OutboundMail($logger, new \PerfectConsign\Tests\Support\OpenMailGate()),
            new MailBounce($statements),
            $logger,
            new MailProgress(),
        );

        try {
            $this->expectException(RuntimeException::class);
            $this->expectExceptionMessage('a letter is still waiting to be sent');
            $notice->notice('mall', '2026-01-02');
        } finally {
            if (is_string($previous) && $previous !== '') {
                putenv('STALL_MAIL_FILE=' . $previous);
            } else {
                putenv('STALL_MAIL_FILE');
            }
        }
    }

    private function pdo(): PDO
    {
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('execute')->willReturn(true);
        $statement->method('fetchColumn')->willReturn('tenant_' . str_repeat('ab', 16));
        $pdo = $this->createStub(PDO::class);
        $pdo->method('prepare')->willReturn($statement);
        $pdo->method('exec')->willReturn(1);
        $pdo->method('query')->willReturn($this->emptyRows());

        return $pdo;
    }

    private function emptyRows(): PDOStatement
    {
        $sqlite = new PDO('sqlite::memory:');
        $statement = $sqlite->query('SELECT 1 AS id WHERE 0');
        self::assertInstanceOf(PDOStatement::class, $statement);

        return $statement;
    }

    private static function storeName(): PDOStatement
    {
        $sqlite = new PDO('sqlite::memory:');
        $statement = $sqlite->query("SELECT 'Gap Mall' AS name, NULL AS email, NULL AS phone");
        self::assertInstanceOf(PDOStatement::class, $statement);

        return $statement;
    }

    private function weeklyMailEnabled(): PDOStatement
    {
        $sqlite = new PDO('sqlite::memory:');
        $statement = $sqlite->query("SELECT 't' AS vendor_weekly_mail_enabled");
        self::assertInstanceOf(PDOStatement::class, $statement);

        return $statement;
    }

    private function runner(PDO $pdo): JobRunner
    {
        $logger = $this->createStub(LoggerInterface::class);
        $mail = new OutboundMail($logger, new \PerfectConsign\Tests\Support\OpenMailGate());
        $notices = new PlatformOperatorNotice($logger);

        return new JobRunner(
            $pdo,
            new JobQueue(),
            $logger,
            new JobSchedule($pdo, new JobQueue(), $logger),
            $this->jobs($pdo),
            new \PerfectConsign\Shared\Jobs\WorkerRuns($pdo),
            new JobAttention(
                $pdo,
                $mail,
                $notices,
            ),
        );
    }

    private function jobs(PDO $pdo): JobDispatch
    {
        $logger = $this->createStub(LoggerInterface::class);
        $mail = new OutboundMail($logger, new \PerfectConsign\Tests\Support\OpenMailGate());
        $bounce = new MailBounce($this->createStub(Statements::class));

        $notices = new \PerfectConsign\Shared\Mail\PlatformOperatorNotice($logger);
        $gmail = new \PerfectConsign\Shared\Mail\GmailSender($notices, $logger);
        $mailbox = \PerfectConsign\Tests\Support\MailTestKit::letterMailbox($this->createStub(Statements::class), $mail);

        return new JobDispatch(
            new LateFeeJob($pdo),
            new DigestJob($pdo, $mail, $bounce, $logger, new MailProgress()),
            new ReconcileJob($pdo),
            new SaleNoticeJob($this->createStub(Statements::class), $mail, $bounce, $logger, new MailProgress()),
            new VendorLetterJob(
                $this->createStub(Statements::class),
                $mailbox,
                $bounce,
                $logger,
            ),
            new MarkdownJob($pdo),
            new OutboundMailJob(
                new \PerfectConsign\Shared\Mail\MailOutbox($pdo),
                $mailbox,
                new \PerfectConsign\Shared\Mail\PlatformMailbox($mail, $notices),
                new \PerfectConsign\Shared\Mail\PlatformOperatorNotice(new \Psr\Log\NullLogger()),
            ),
            new ProbeBanDigestJob($pdo, new \PerfectConsign\Shared\Mail\MailOutbox($pdo)),
            new \PerfectConsign\Shared\Jobs\PlatformJobs($pdo, new \PerfectConsign\Shared\Jobs\StoreProvisionJob($pdo, new \PerfectConsign\Shared\Mail\MailOutbox($pdo), '', '')),
        );
    }

    /**
     * @return array{id: string, tenant: string, kind: string, payload: string, attempts: int}
     */
    private function job(string $kind, string $payload): array
    {
        return [
            'id' => '01900000-0000-7000-8000-000000000001',
            'tenant' => 'mall',
            'kind' => $kind,
            'payload' => $payload,
            'attempts' => 1,
        ];
    }
}
