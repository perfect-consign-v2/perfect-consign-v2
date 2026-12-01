<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

/**
 * One mail, ready for a transport: the body is already signed by its sender
 * (SenderIdentity::sign), and the address and subject were already checked.
 */
final class MailMessage
{
    public function __construct(
        public readonly string $to,
        public readonly string $subject,
        public readonly string $body,
        public readonly SenderIdentity $sender,
    ) {
    }
}
