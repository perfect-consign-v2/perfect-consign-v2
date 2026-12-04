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
     * The subject is kept only when a store's mail goes to its owner alone and this mail is stopped.
     */
    public function refusal(string $address, string $subject): ?string;
}
