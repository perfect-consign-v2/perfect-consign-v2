<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Inventory;

/**
 * The photo formats an item photo may be. The value is the media type the photo is served as.
 */
enum PhotoKind: string
{
    case Jpeg = 'image/jpeg';
    case Png = 'image/png';
    case Webp = 'image/webp';

    public static function of(string $bytes): ?self
    {
        if (str_starts_with($bytes, "\xFF\xD8\xFF")) {
            return self::Jpeg;
        }
        if (str_starts_with($bytes, "\x89PNG\r\n\x1a\n")) {
            return self::Png;
        }
        if (strlen($bytes) >= 12 && str_starts_with($bytes, 'RIFF') && substr($bytes, 8, 4) === 'WEBP') {
            return self::Webp;
        }

        return null;
    }

    public function extension(): string
    {
        return match ($this) {
            self::Jpeg => 'jpg',
            self::Png => 'png',
            self::Webp => 'webp',
        };
    }
}
