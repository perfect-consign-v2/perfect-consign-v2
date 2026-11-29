<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

/**
 * The address shape mail is allowed to leave with. It is narrower than the sign-in and contact
 * forms: an address goes into the SMTP envelope as `<address>` and into the To header, so angle
 * brackets, commas, quotes, semicolons, colons, parentheses, backslashes, whitespace, and control
 * characters are refused rather than escaped. The local part is RFC 5322 atext and dots; the
 * domain is dot-separated letters, digits, and hyphens with at least one dot.
 */
final class MailAddress
{
    public const MAX_LENGTH = 200;

    private const PATTERN = "/\\A[A-Za-z0-9!#$%&'*+\\/=?^_`{|}~.-]+@[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)+\\z/";

    public static function deliverable(string $address): bool
    {
        return strlen($address) <= self::MAX_LENGTH && preg_match(self::PATTERN, $address) === 1;
    }
}
