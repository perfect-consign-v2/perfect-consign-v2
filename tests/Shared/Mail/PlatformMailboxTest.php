<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Mail;

use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\PlatformMailbox;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PerfectConsign\Shared\Mail\SenderIdentity;
use PHPUnit\Framework\TestCase;
use Psr\Log\AbstractLogger;

final class PlatformMailboxTest extends TestCase
{
    /** @var array<string, string|false> */
    private array $previous = [];

    protected function tearDown(): void
    {
        foreach ($this->previous as $key => $value) {
            if ($value === false) {
                putenv($key);
            } else {
                putenv($key . '=' . $value);
            }
        }
        $this->previous = [];
    }

    public function testReadyWhenMailIsCapturedOrConfigured(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-platform-ready-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        $this->setEnv('STALL_MAIL_FILE', $path);
        try {
            $log = $this->silentLog();
            $mailbox = new PlatformMailbox(
                new OutboundMail($log, new \PerfectConsign\Tests\Support\OpenMailGate()),
                new PlatformOperatorNotice($log),
            );
            self::assertTrue($mailbox->ready());
        } finally {
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    public function testAMailTheGateStopsIsNotSentAndIsCopiedToTheFileMarkedNotSent(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-platform-held-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        $this->setEnv('STALL_MAIL_FILE', $path);
        try {
            $log = $this->silentLog();
            $mailbox = new PlatformMailbox(
                new OutboundMail($log, new \PerfectConsign\Tests\Support\OpenMailGate('test address, not sent')),
                new PlatformOperatorNotice($log),
            );
            self::assertSame('test address, not sent', $mailbox->send('ada@example.test', 'Subject', "Body\n", 'test purpose'));
            $text = file_get_contents($path);
            self::assertIsString($text);
            self::assertStringContainsString("Not sent: test address, not sent\nTo: ada@example.test\nSubject: Subject\n", $text);
        } finally {
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    public function testPlatformMailGoesOutAsPerfectConsignAndAStoreSenderAsTheStore(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-platform-sender-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        $this->setEnv('STALL_MAIL_FILE', $path);
        $this->setEnv('STALL_MAIL_FROM', 'notifications@mail.example.test');
        try {
            $log = $this->silentLog();
            $mailbox = new PlatformMailbox(
                new OutboundMail($log, new \PerfectConsign\Tests\Support\OpenMailGate()),
                new PlatformOperatorNotice($log),
            );
            self::assertNull($mailbox->send('ada@example.test', 'Platform', "Body\n", 'test purpose'));
            $mailbox->send(
                'ada@example.test',
                'Store',
                "Body\n",
                'test purpose',
                SenderIdentity::store('Cedar Consign', null, '555-0100'),
            );
            $text = file_get_contents($path);
            self::assertIsString($text);
            self::assertStringContainsString('From: "Perfect Consign" <notifications@mail.example.test>', $text);
            self::assertStringContainsString('From: "Cedar Consign" <notifications@mail.example.test>', $text);
            self::assertStringContainsString("To reach Cedar Consign, call 555-0100.\n", $text);
            self::assertStringNotContainsString('Reply-To:', $text);
        } finally {
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    public function testPlatformMailIgnoresTheOldGmailSettingsAndGoesThroughTheOneTransport(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-platform-send-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        $this->setEnv('STALL_MAIL_FILE', $path);
        $this->setEnv('STALL_GMAIL_ADDRESS', 'ops@example.test');
        $this->setEnv('STALL_GMAIL_APP_PASSWORD', 'secret');
        $log = $this->silentLog();
        $mailbox = new PlatformMailbox(
            new OutboundMail($log, new \PerfectConsign\Tests\Support\OpenMailGate()),
            new PlatformOperatorNotice($log),
        );
        $mailbox->send('ada@example.test', 'Subject', "Body\n", 'test purpose');
        $text = file_get_contents($path);
        self::assertIsString($text);
        self::assertStringContainsString('To: ada@example.test', $text);
        if (is_file($path)) {
            unlink($path);
        }
    }

    private function setEnv(string $key, string $value): void
    {
        if (!array_key_exists($key, $this->previous)) {
            $this->previous[$key] = getenv($key);
        }
        putenv($key . '=' . $value);
    }

    private function silentLog(): AbstractLogger
    {
        return new class extends AbstractLogger {
            public function log($level, string|\Stringable $message, array $context = []): void
            {
            }
        };
    }
}
