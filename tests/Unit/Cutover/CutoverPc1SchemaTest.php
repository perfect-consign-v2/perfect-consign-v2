<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Unit\Cutover;

use PDO;
use PHPUnit\Framework\TestCase;
use RuntimeException;

require_once dirname(__DIR__, 3) . '/bin/cutover-pc1-schema.php';

/**
 * The PC1 shape tool keeps setting names and never their values, and finds
 * the store's schema only from a real store id.
 */
final class CutoverPc1SchemaTest extends TestCase
{
    public function testSettingNamesAreKeptAndTheirValuesAreNot(): void
    {
        $keys = cutoverPc1Keys([
            'tax_rate' => '8.75',
            'mail' => ['smtp_password' => 'secret', 'from' => 'becca@example.test'],
            'tags' => ['a', 'b'],
        ], '');

        self::assertSame(['tax_rate', 'mail', 'mail.smtp_password', 'mail.from', 'tags'], $keys);
        self::assertStringNotContainsString('secret', implode(' ', $keys));
        self::assertStringNotContainsString('8.75', implode(' ', $keys));
    }

    public function testAStoreIdThatIsNotAUuidIsRefusedBeforeAnyQuery(): void
    {
        $pdo = $this->createMock(PDO::class);
        $pdo->expects(self::never())->method('prepare');
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('the PC1 store id is not a uuid');
        cutoverPc1SchemaName($pdo, "x'; DROP SCHEMA public; --");
    }
}
