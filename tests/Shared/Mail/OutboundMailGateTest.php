<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Mail;

use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\SenderIdentity;
use PerfectConsign\Tests\Support\OpenMailGate;
use PerfectConsign\Tests\Support\TestEnv;
use PHPUnit\Framework\TestCase;
use Psr\Log\NullLogger;

final class OutboundMailGateTest extends TestCase
{
    public function testAStoppedMailIsNotSentButIsCopiedToTheMailFileWithTheReason(): void
    {
        $path = $this->file();
        try {
            $reason = TestEnv::with(
                ['STALL_MAIL_TRANSPORT' => 'smtp', 'STALL_MAIL_FILE' => $path, 'STALL_SMTP_HOST' => null],
                static fn (): ?string => (new OutboundMail(new NullLogger(), new OpenMailGate('not on the dev recipient list, not sent')))
                    ->deliver('ada@gmail.example', 'Hello', 'Body'),
            );
            self::assertSame('not on the dev recipient list, not sent', $reason);
            $text = (string) file_get_contents($path);
            self::assertStringContainsString("Not sent: not on the dev recipient list, not sent\nTo: ada@gmail.example\n", $text);
        } finally {
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    public function testAStoppedMailWithNoMailFileIsOnlyLogged(): void
    {
        $reason = TestEnv::with(
            ['STALL_MAIL_TRANSPORT' => null, 'STALL_MAIL_FILE' => null],
            static fn (): ?string => (new OutboundMail(new NullLogger(), new OpenMailGate('test address, not sent')))
                ->deliver('ada@example.test', 'Hello', 'Body'),
        );
        self::assertSame('test address, not sent', $reason);
    }

    public function testAnAllowedStoreMailGoesOutUnderTheStoreNameWithReplyTo(): void
    {
        $path = $this->file();
        try {
            $reason = TestEnv::with(
                ['STALL_MAIL_TRANSPORT' => 'file', 'STALL_MAIL_FILE' => $path, 'STALL_MAIL_FROM' => 'notifications@mail.example.test'],
                static fn (): ?string => (new OutboundMail(new NullLogger(), new OpenMailGate()))->deliver(
                    'ada@example.test',
                    'Receipt 7',
                    'Body',
                    SenderIdentity::store('Harbor Antique', 'desk@harbor-antique.test', null),
                ),
            );
            self::assertNull($reason);
            $text = (string) file_get_contents($path);
            self::assertStringContainsString(
                "From: \"Harbor Antique\" <notifications@mail.example.test>\nReply-To: <desk@harbor-antique.test>\nTo: ada@example.test\nSubject: Receipt 7\n\nBody\n",
                $text,
            );
            self::assertStringNotContainsString('Not sent', $text);
        } finally {
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    private function file(): string
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-gate-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }

        return $path;
    }
}
