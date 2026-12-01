<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

/**
 * Sends one store letter now (LetterMailbox, AccountMailbox). Null when the
 * letter was handed to the transport; the reason, in plain words, when a
 * safety check stopped it.
 */
interface LetterSender
{
    public function send(string $to, string $subject, string $body, string $purpose): ?string;
}
