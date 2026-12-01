<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Mail;

use PerfectConsign\Feature\Mall\ReceiptMailSettings;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Tests\Support\OpenMailGate;
use PerfectConsign\Tests\Support\TestEnv;
use PHPUnit\Framework\TestCase;
use Psr\Log\NullLogger;

final class LetterMailboxTest extends TestCase
{
    public function testAStoreIsReadyWheneverThePlatformMailIsSetUp(): void
    {
        self::assertTrue(TestEnv::with(
            ['STALL_MAIL_TRANSPORT' => 'file', 'STALL_MAIL_FILE' => sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-letter-ready.txt'],
            fn (): bool => $this->mailbox()->ready(),
        ));
    }

    public function testNoStoreCanSendWhenThePlatformMailIsNotSetUp(): void
    {
        self::assertFalse(TestEnv::with(
            ['STALL_MAIL_TRANSPORT' => null, 'STALL_MAIL_FILE' => null],
            fn (): bool => $this->mailbox()->ready(),
        ));
    }

    public function testALetterGoesOutUnderTheStoreName(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-letter-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        try {
            $held = TestEnv::with(
                ['STALL_MAIL_TRANSPORT' => 'file', 'STALL_MAIL_FILE' => $path],
                fn (): ?string => $this->mailbox()->send('ada@shop.example', 'Pickup', 'Your items are ready.'),
            );
            $text = file_get_contents($path);
            self::assertIsString($text);
            self::assertStringContainsString('Gap Mall', $text);
            self::assertStringContainsString('desk@gap-mall.example', $text);
            self::assertStringContainsString('Subject: Pickup', $text);
            self::assertNull($held);
        } finally {
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    private function mailbox(): LetterMailbox
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('rows')->willReturn([
            ['name' => 'Gap Mall', 'email' => 'desk@gap-mall.example', 'phone' => null],
        ]);

        return new LetterMailbox(new ReceiptMailSettings($statements), new OutboundMail(new NullLogger(), new OpenMailGate()));
    }
}
