<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Party;

/** How a vendor is paid: on the payout run (pay), in store credit only, or held. */
final class PayoutMode
{
    /** @var list<string> */
    public const ALL = ['pay', 'credit_only', 'hold'];

    public static function parse(string $posted): string
    {
        if (!in_array($posted, self::ALL, true)) {
            throw new \InvalidArgumentException('Choose how they get paid.');
        }

        return $posted;
    }
}
