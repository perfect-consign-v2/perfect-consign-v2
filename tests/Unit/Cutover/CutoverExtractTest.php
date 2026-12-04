<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Unit\Cutover;

use PDO;
use PHPUnit\Framework\TestCase;
use RuntimeException;

/**
 * The PC1 copy names its tables only through checked, quoted identifiers,
 * finds the store's schema only from a real store id, and never writes over
 * an earlier copy.
 */
final class CutoverExtractTest extends TestCase
{
    public static function setUpBeforeClass(): void
    {
        require_once dirname(__DIR__, 3) . '/bin/cutover-extract.php';
    }

    public function testAStoreIdThatIsNotAUuidIsRefusedBeforeAnyQuery(): void
    {
        $pdo = $this->createMock(PDO::class);
        $pdo->expects(self::never())->method('prepare');
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('the PC1 store id is not a uuid');
        cutoverSchemaName($pdo, "x'; DROP SCHEMA public; --");
    }

    public function testANameThatCouldBreakOutOfItsQuotesIsRefused(): void
    {
        self::assertSame('"consignor_booth_assignments"', cutoverQuoted('consignor_booth_assignments'));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 has a name this tool will not quote');
        cutoverQuoted('items"; DROP TABLE items; --');
    }

    public function testAnOldCopyIsNeverWrittenOver(): void
    {
        $pdo = $this->createMock(PDO::class);
        $pdo->expects(self::never())->method('exec');
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('refusing to write over');
        cutoverExtract($pdo, 'beccas-bargains', sys_get_temp_dir());
    }
}
