<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Inventory;

use PerfectConsign\Feature\Inventory\IntakeCatalog;
use PerfectConsign\Shared\Database\Statements;
use PDO;
use PHPUnit\Framework\TestCase;

final class StoredVendorLabelTest extends TestCase
{
    public function testAVendorPieceIsLabelledWithCodeAndName(): void
    {
        $catalog = new IntakeCatalog(new Statements($this->createStub(PDO::class)));

        self::assertSame("#A12 \u{2014} Ada Lovelace", $catalog->storedVendorLabel('A12', 'Ada Lovelace'));
        self::assertSame($catalog->label('7', 'Bo'), $catalog->storedVendorLabel('7', 'Bo'));
    }

    public function testAStorePieceHasNoVendorLabel(): void
    {
        $catalog = new IntakeCatalog(new Statements($this->createStub(PDO::class)));

        self::assertSame('', $catalog->storedVendorLabel(null, null));
        self::assertSame('', $catalog->storedVendorLabel('', 'Ada'));
    }

    public function testACodeWithoutAStoredNameIsRefused(): void
    {
        $catalog = new IntakeCatalog(new Statements($this->createStub(PDO::class)));

        $this->expectException(\InvalidArgumentException::class);
        $this->expectExceptionMessage('expected a string');
        $catalog->storedVendorLabel('A12', null);
    }
}
