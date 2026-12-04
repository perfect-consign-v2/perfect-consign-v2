<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PerfectConsign\Shared\Mail\MailGate;

/**
 * A safety gate that lets every address through, or stops every one with a
 * set reason, for tests that do not reach the database's lists.
 */
final class OpenMailGate implements MailGate
{
    public function __construct(private readonly ?string $reason = null)
    {
    }

    public function refusal(string $address, string $subject): ?string
    {
        unset($address, $subject);

        return $this->reason;
    }
}
