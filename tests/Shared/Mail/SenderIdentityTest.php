<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Mail;

use PerfectConsign\Shared\Mail\SenderIdentity;
use PHPUnit\Framework\TestCase;

final class SenderIdentityTest extends TestCase
{
    public function testPlatformMailIsPerfectConsignWithNoReplyToAndNoFooter(): void
    {
        $sender = SenderIdentity::platform();
        self::assertSame('Perfect Consign', $sender->name);
        self::assertNull($sender->replyTo);
        self::assertSame("Body\n", $sender->sign("Body\n"));
    }

    public function testAStoreWithAContactEmailGetsRepliesAndNoFooter(): void
    {
        $sender = SenderIdentity::store('Cedar Consign', ' Desk@Cedar-Consign.test ', '555-0100');
        self::assertSame('Cedar Consign', $sender->name);
        self::assertSame('desk@cedar-consign.test', $sender->replyTo);
        self::assertSame("Body\n", $sender->sign("Body\n"));
    }

    public function testAStoreWithNoEmailEndsItsMailWithItsPhone(): void
    {
        $sender = SenderIdentity::store('Cedar Consign', null, '555-0100');
        self::assertNull($sender->replyTo);
        self::assertSame("Body\n\nTo reach Cedar Consign, call 555-0100.\n", $sender->sign("Body\n\n"));
    }

    public function testAStoreWithNoEmailAndNoPhoneSaysToVisit(): void
    {
        $sender = SenderIdentity::store('Cedar Consign', '', '  ');
        self::assertSame("Body\n\nTo reach Cedar Consign, visit the store.\n", $sender->sign('Body'));
    }

    public function testAContactEmailTheMailCannotCarryCountsAsNone(): void
    {
        $sender = SenderIdentity::store('Cedar Consign', 'desk<@cedar.test', null);
        self::assertNull($sender->replyTo);
        self::assertStringContainsString('visit the store', $sender->sign('Body'));
    }

    public function testAStoreNameThatCouldBreakAHeaderIsRefused(): void
    {
        $this->expectException(\InvalidArgumentException::class);
        SenderIdentity::store("Cedar\nBcc: eve@evil.test", null, null);
    }

    public function testABlankStoreNameIsRefused(): void
    {
        $this->expectException(\InvalidArgumentException::class);
        SenderIdentity::store('   ', null, null);
    }
}
