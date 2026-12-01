<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Password;

use PDO;
use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Feature\Password\EmailChangeLetter;
use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Tests\Support\OpenMailGate;
use PerfectConsign\Shared\Tenant\TenantRecord;
use PerfectConsign\Tests\Support\MailTestKit;
use PerfectConsign\Tests\Support\TestEnv;
use PHPUnit\Framework\TestCase;
use Psr\Log\NullLogger;

final class EmailChangeLetterTest extends TestCase
{
    public function testBothLettersGoOutUnderTheStoreName(): void
    {
        $rows = $this->createStub(Statements::class);
        $rows->method('rows')->willReturn([['name' => 'Demo Mall', 'email' => null, 'phone' => '555-0100']]);
        $letters = $this->letters(MailTestKit::letterMailbox($rows, new OutboundMail(new NullLogger(), new OpenMailGate())));
        $file = tempnam(sys_get_temp_dir(), 'email-change-');
        self::assertIsString($file);
        try {
            $ready = TestEnv::with(['STALL_MAIL_FILE' => $file], function () use ($letters): bool {
                $ready = $letters->ready($this->tenant());
                $letters->send($this->tenant(), 'owner', 'old@example.test', 'new@example.test', 'https://example.test', str_repeat('t', 43));

                return $ready;
            });
            $mail = (string) file_get_contents($file);
        } finally {
            unlink($file);
        }

        self::assertTrue($ready);
        self::assertStringContainsString("To: new@example.test\nSubject: Confirm your new sign-in email\n", $mail);
        self::assertStringContainsString('https://example.test/demo/email-change/' . str_repeat('t', 43) . "\n", $mail);
        self::assertStringContainsString("To: old@example.test\nSubject: Your sign-in email may change\n", $mail);
        self::assertStringContainsString('"Demo Mall"', $mail);
        self::assertStringContainsString('555-0100', $mail);
    }

    public function testBothLettersGoThroughTheStoreMailbox(): void
    {
        $store = $this->createMock(LetterMailbox::class);
        $store->method('ready')->willReturn(true);
        $store->expects($this->exactly(2))->method('send');

        $this->letters($store)->send($this->tenant(), 'owner', 'old@example.test', 'new@example.test', 'https://example.test', str_repeat('t', 43));
    }

    public function testWhenThePlatformMailIsNotSetUpTheChangeIsNotReady(): void
    {
        $store = $this->createStub(LetterMailbox::class);
        $store->method('ready')->willReturn(false);
        $letters = $this->letters($store);

        $ready = TestEnv::with(
            ['STALL_MAIL_TRANSPORT' => null, 'STALL_MAIL_FILE' => null],
            fn (): bool => $letters->ready($this->tenant()),
        );

        self::assertFalse($ready);
        self::assertSame('Mail is not set up yet, so a new sign-in email cannot be confirmed.', EmailChangeLetter::NO_MAIL);
    }

    private function letters(LetterMailbox $store): EmailChangeLetter
    {
        $pdo = $this->createStub(PDO::class);
        $pdo->method('exec')->willReturn(1);
        $logger = new NullLogger();

        return new EmailChangeLetter(
            new DatabaseRole($pdo),
            $store,
            $logger,
            new \PerfectConsign\Shared\Mail\MailFallback(new \PerfectConsign\Shared\Database\Statements($pdo), new \Psr\Log\NullLogger()),
        );
    }

    private function tenant(): TenantRecord
    {
        return new TenantRecord(
            '01900000-0000-7000-8000-0000000000c1',
            'demo',
            'tenant_00000000000000000000000000000000',
            'stall_poster',
            'Demo Mall',
        );
    }
}
