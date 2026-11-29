<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Http;

use PerfectConsign\Shared\Http\Csv;
use PHPUnit\Framework\TestCase;

final class CsvTest extends TestCase
{
    public function testACommaStaysInItsCellAndAFormulaIsText(): void
    {
        $text = Csv::document(
            ['vendor', 'amount'],
            [
                ['vendor' => 'Ada, Lane', 'amount' => '-500'],
                ['vendor' => '=1+1', 'amount' => '+10'],
                ['vendor' => '@cmd', 'amount' => '-2+2'],
            ]
        );

        self::assertStringContainsString('"Ada, Lane"', $text);
        self::assertStringContainsString("'=1+1", $text);
        self::assertStringContainsString("'+10", $text);
        self::assertStringContainsString("'@cmd", $text);
        self::assertStringContainsString('-500', $text);
        self::assertStringNotContainsString("'-500", $text);
        self::assertStringContainsString("'-2+2", $text);
        self::assertSame('-500', Csv::protect('-500'));
        self::assertSame("'=1+1", Csv::protect('=1+1'));
    }

    public function testABufferThatReadsBackShortIsRefused(): void
    {
        stream_wrapper_register('pcshortcsv', ShortReadStream::class);
        try {
            $this->expectException(\RuntimeException::class);
            $this->expectExceptionMessage('could not read a csv buffer');
            Csv::document(['amount'], [['amount' => '-500']], 'pcshortcsv://sheet');
        } finally {
            stream_wrapper_unregister('pcshortcsv');
        }
    }
}

/**
 * A buffer that takes every byte written and gives none of them back.
 */
final class ShortReadStream
{
    public mixed $context = null;

    public function stream_open(string $path, string $mode, int $options, ?string &$opened): bool
    {
        return true;
    }

    public function stream_write(string $data): int
    {
        return strlen($data);
    }

    public function stream_read(int $count): string
    {
        return '';
    }

    public function stream_eof(): bool
    {
        return true;
    }

    public function stream_seek(int $offset, int $whence): bool
    {
        return true;
    }

    public function stream_tell(): int
    {
        return 0;
    }

    /**
     * @return array<string, int>
     */
    public function stream_stat(): array
    {
        return ['size' => 0];
    }
}
