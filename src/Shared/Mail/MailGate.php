<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

/**
 * The safety checks every mail passes before it reaches a transport.
 */
interface MailGate
{
    /**
     * Why a mail to this address must not be sent, in plain words, or null when it may go.
     */
    public function refusal(string $address): ?string;
}
