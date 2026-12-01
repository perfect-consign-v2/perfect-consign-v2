<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Integration\Jobs;

use PerfectConsign\Shared\Mail\MailDevRecipients;
use PerfectConsign\Tests\Support\PlatformOwner;
use PerfectConsign\Tests\Support\TestEnv;
use PHPUnit\Framework\TestCase;

final class MailDevRecipientsTest extends TestCase
{
    private const ADDRESS = 'dev-list-check@mail.perfectconsign.com';

    protected function setUp(): void
    {
        $this->clean();
    }

    protected function tearDown(): void
    {
        $this->clean();
    }

    public function testAnAddressIsAddedOnceListedAndRemoved(): void
    {
        $list = new MailDevRecipients(PlatformOwner::pdo());

        self::assertTrue($list->add('  Dev-List-Check@Mail.PerfectConsign.com ', 'admin@platform.test', ' for testing '));
        self::assertFalse($list->add(self::ADDRESS, 'admin@platform.test', null));
        $row = array_values(array_filter($list->all(), static fn (array $row): bool => $row['address'] === self::ADDRESS));
        self::assertCount(1, $row);
        self::assertSame('admin@platform.test', $row[0]['added_by']);
        self::assertSame('for testing', $row[0]['note']);
        self::assertTrue($list->remove(self::ADDRESS));
        self::assertFalse($list->remove(self::ADDRESS));
    }

    public function testATestAddressIsRefusedBecauseItNeverGetsMail(): void
    {
        $this->expectException(\InvalidArgumentException::class);
        $this->expectExceptionMessage('that is a test address, which never gets mail');
        (new MailDevRecipients(PlatformOwner::pdo()))->add('ada@example.test', 'admin@platform.test', null);
    }

    public function testSetupAddsTheAdminAddressButNeverATestAddress(): void
    {
        $list = new MailDevRecipients(PlatformOwner::pdo());

        self::assertNull(TestEnv::with(
            ['STALL_PLATFORM_ADMIN_EMAIL' => 'ops@platform.test'],
            static fn (): ?string => $list->seedPlatformAdmin(),
        ));
        self::assertSame(self::ADDRESS, TestEnv::with(
            ['STALL_PLATFORM_ADMIN_EMAIL' => self::ADDRESS],
            static fn (): ?string => $list->seedPlatformAdmin(),
        ));
        self::assertNull(TestEnv::with(
            ['STALL_PLATFORM_ADMIN_EMAIL' => self::ADDRESS],
            static fn (): ?string => $list->seedPlatformAdmin(),
        ));
    }

    private function clean(): void
    {
        $statement = PlatformOwner::pdo()->prepare('DELETE FROM platform.mail_dev_recipients WHERE address = ?');
        $statement->execute([self::ADDRESS]);
    }
}
