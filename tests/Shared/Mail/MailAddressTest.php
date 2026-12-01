<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Mail;

use InvalidArgumentException;
use PDO;
use PerfectConsign\Shared\Mail\MailAddress;
use PerfectConsign\Shared\Mail\MailOutbox;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\SmtpClient;
use PHPUnit\Framework\TestCase;
use Psr\Log\NullLogger;

final class MailAddressTest extends TestCase
{
    public function testAPlainAddressIsDeliverable(): void
    {
        foreach (['ada@example.test', 'ada.lovelace+shop@mail.example.co.uk', "o'brien@example.ie", 'x_y-z@sub-domain.example.test'] as $address) {
            self::assertTrue(MailAddress::deliverable($address), $address);
        }
    }

    public function testAnAddressThatCouldBreakTheEnvelopeIsRefused(): void
    {
        $refused = [
            'ada@example.test>, eve@evil.test',
            '<ada@example.test>',
            'ada@example.test,eve@evil.test',
            'ada;eve@example.test',
            '"ada"@example.test',
            'ada(comment)@example.test',
            'ada\\@example.test',
            'ada:x@example.test',
            "ada@example.test\r\nRCPT TO:<eve@evil.test>",
            "ada\t@example.test",
            'ada @example.test',
            'ada@localhost',
            'ada@@example.test',
            '@example.test',
            'ada@',
            'ada@exa_mple.com',
            'ada@' . str_repeat('a', 193) . '.com',
        ];
        foreach ($refused as $address) {
            self::assertFalse(MailAddress::deliverable($address), $address);
        }
    }

    public function testTheOutboxRefusesAnAddressThatCouldBreakTheEnvelope(): void
    {
        $pdo = $this->createMock(PDO::class);
        $pdo->expects($this->never())->method('prepare');
        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('that email is not an email address');
        (new MailOutbox($pdo))->file('platform', MailOutbox::MAILBOX_PLATFORM, 'probe', 'ada@example.test>, eve@evil.test', 'Hello', 'Body');
    }

    public function testTheSenderRefusesTheAddressBeforeItConnects(): void
    {
        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('mail was refused');
        (new SmtpClient('127.0.0.1', 1, 'user', 'secret', 'shop@example.test', new NullLogger()))
            ->send('ada@example.test>, eve@evil.test', 'Hello', 'Body');
    }

    public function testDirectDeliveryRefusesTheAddress(): void
    {
        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('mail was refused');
        (new OutboundMail(new NullLogger(), new \PerfectConsign\Tests\Support\OpenMailGate()))->deliver('ada@example.test,eve@evil.test', 'Hello', 'Body');
    }
}
