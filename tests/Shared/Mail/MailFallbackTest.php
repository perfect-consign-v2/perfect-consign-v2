<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Mail;

use PDO;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Mail\LetterSender;
use PerfectConsign\Shared\Mail\MailDeliveryFailed;
use PerfectConsign\Shared\Mail\MailFallback;
use PerfectConsign\Shared\Mail\MailSettings;
use PerfectConsign\Tests\Support\MailTestKit;
use PHPUnit\Framework\TestCase;
use Psr\Log\NullLogger;

final class MailFallbackTest extends TestCase
{
    public function testAPassingFailureIsFiledForTheWorkerToTryAgain(): void
    {
        $outbox = $this->outbox();
        (new MailFallback($outbox, new NullLogger()))->send(
            $this->failing(new \RuntimeException('smtp send failed')),
            'gapmall',
            ' Ada@Example.Test ',
            'Receipt 4',
            'Body',
            'receipt mail was refused',
        );

        self::assertCount(1, $outbox->filed);
        self::assertStringContainsString('platform.file_outbound_mail', $outbox->filed[0]['sql']);
        self::assertSame(['gapmall', 'mall', 'receipt mail was refused', 'ada@example.test', 'Receipt 4', 'Body'], $outbox->filed[0]['params']);
    }

    public function testARefusedAddressIsMarkedBouncedAndNotFiled(): void
    {
        $outbox = $this->outbox();
        try {
            (new MailFallback($outbox, new NullLogger()))->send(
                $this->failing(new MailDeliveryFailed(550, 'rcpt', 'no such user')),
                'gapmall',
                'ada@example.test',
                'Receipt 4',
                'Body',
                'receipt mail was refused',
            );
            self::fail('a refused address was kept');
        } catch (MailDeliveryFailed $refused) {
            self::assertTrue($refused->permanent());
        }

        self::assertCount(1, $outbox->filed);
        self::assertStringContainsString('platform.suppress_mail_address', $outbox->filed[0]['sql']);
        self::assertStringContainsString('email_bounced = true', $outbox->changed);
    }

    public function testMailThatIsNotSetUpIsNotFiled(): void
    {
        $outbox = $this->outbox();
        $this->expectExceptionMessage(MailSettings::NOT_SET_UP);
        try {
            (new MailFallback($outbox, new NullLogger()))->send(
                $this->failing(new \RuntimeException(MailSettings::NOT_SET_UP)),
                'gapmall',
                'ada@example.test',
                'Receipt 4',
                'Body',
                'receipt mail was refused',
            );
        } finally {
            self::assertSame([], $outbox->filed);
        }
    }

    public function testWhenTheOutboxCannotBeReachedTheSendFailureIsThrown(): void
    {
        $this->expectException(\RuntimeException::class);
        $this->expectExceptionMessage('smtp send failed');
        MailTestKit::refusingFallback()->send(
            $this->failing(new \RuntimeException('smtp send failed')),
            'gapmall',
            'ada@example.test',
            'Receipt 4',
            'Body',
            'receipt mail was refused',
        );
    }

    public function testASentLetterIsNotFiled(): void
    {
        $outbox = $this->outbox();
        $sender = new class implements LetterSender {
            public function send(string $to, string $subject, string $body, string $purpose): ?string
            {
                return null;
            }
        };
        (new MailFallback($outbox, new NullLogger()))->send($sender, 'gapmall', 'ada@example.test', 'Receipt 4', 'Body', 'receipt');

        self::assertSame([], $outbox->filed);
    }

    private function failing(\Throwable $error): LetterSender
    {
        return new class ($error) implements LetterSender {
            public function __construct(private readonly \Throwable $error)
            {
            }

            public function send(string $to, string $subject, string $body, string $purpose): ?string
            {
                throw $this->error;
            }
        };
    }

    private function outbox(): RecordingStatements
    {
        return new RecordingStatements(new PDO('sqlite::memory:'));
    }
}

final class RecordingStatements extends Statements
{
    /** @var list<array{sql: string, params: list<mixed>}> */
    public array $filed = [];

    public string $changed = '';

    public function bound(string $sql, array $params): array
    {
        $this->filed[] = ['sql' => $sql, 'params' => array_values($params)];

        return [['id' => '01900000-0000-7000-8000-00000000c301']];
    }

    public function change(string $sql, array $params): void
    {
        $this->changed .= $sql;
    }
}
