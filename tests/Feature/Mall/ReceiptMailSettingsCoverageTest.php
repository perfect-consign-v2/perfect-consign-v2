<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Mall;

use PerfectConsign\Feature\Mall\ReceiptMailSettings;
use PerfectConsign\Shared\Database\Statements;
use PHPUnit\Framework\TestCase;

final class ReceiptMailSettingsCoverageTest extends TestCase
{
    public function testTheStoreMailReadsAsTheStoreWithRepliesToItsEmail(): void
    {
        $sender = $this->settings([['name' => 'Gap Mall', 'email' => 'desk@gap-mall.test', 'phone' => '555-0100']])->sender();

        self::assertSame('Gap Mall', $sender->name);
        self::assertSame('desk@gap-mall.test', $sender->replyTo);
    }

    public function testAStoreWithoutAnEmailHasNoReplyToAndSaysHowToReachIt(): void
    {
        $sender = $this->settings([['name' => 'Gap Mall', 'email' => null, 'phone' => '555-0100']])->sender();

        self::assertNull($sender->replyTo);
        self::assertStringContainsString('555-0100', $sender->sign('Hello'));
    }

    public function testAMissingMallRowIsRefused(): void
    {
        $this->expectException(\RuntimeException::class);
        $this->expectExceptionMessage('the store settings row is missing');
        $this->settings([])->sender();
    }

    /**
     * @param list<array<string, mixed>> $rows
     */
    private function settings(array $rows): ReceiptMailSettings
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('rows')->willReturn($rows);

        return new ReceiptMailSettings($statements);
    }
}
