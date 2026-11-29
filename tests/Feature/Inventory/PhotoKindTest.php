<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Inventory;

use PerfectConsign\Feature\Inventory\PhotoKind;
use PHPUnit\Framework\TestCase;

final class PhotoKindTest extends TestCase
{
    public function testEachPhotoFormatIsKnownByItsLeadingBytes(): void
    {
        self::assertSame(PhotoKind::Jpeg, PhotoKind::of("\xFF\xD8\xFF\xE0rest-of-jpeg"));
        self::assertSame(PhotoKind::Png, PhotoKind::of("\x89PNG\r\n\x1a\n\0\0\0\rIHDR"));
        self::assertSame(PhotoKind::Webp, PhotoKind::of("RIFF\x24\0\0\0WEBPVP8 "));
        self::assertSame(PhotoKind::Webp, PhotoKind::of("RIFF\0\0\0\0WEBP"));
        self::assertSame('image/jpeg', PhotoKind::of("\xFF\xD8\xFF")?->value);
        self::assertSame('png', PhotoKind::of("\x89PNG\r\n\x1a\n")?->extension());
    }

    public function testAnythingElseIsNotAPhoto(): void
    {
        foreach ([
            '',
            "\xFF\xD8",
            "\x89PNG\n\x1a\n",
            'GIF89a',
            'RIFF0000WAVEfmt ',
            "RIFF\0\0\0\0WEB",
            "xxRIFF\0\0\0\0WEBP",
            '<svg xmlns="http://www.w3.org/2000/svg"/>',
        ] as $bytes) {
            self::assertNull(PhotoKind::of($bytes), bin2hex($bytes));
        }
    }
}
