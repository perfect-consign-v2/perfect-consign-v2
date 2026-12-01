<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

/**
 * Who a mail reads as coming from. Every mail leaves from the platform address
 * (STALL_MAIL_FROM); the name shown is the store's name for store mail and
 * "Perfect Consign" for platform mail. A store's replies go to the store's
 * contact email. A store with no contact email gets no Reply-To, and its mail
 * ends with how to reach the store instead, so a customer is never pointed at
 * the platform's inbox with a store question.
 */
final class SenderIdentity
{
    public const PLATFORM_NAME = 'Perfect Consign';

    private function __construct(
        public readonly string $name,
        public readonly ?string $replyTo,
        private readonly string $footer,
    ) {
    }

    public static function platform(): self
    {
        return new self(self::PLATFORM_NAME, null, '');
    }

    /**
     * A contact email the mail system cannot carry (MailAddress) is treated as
     * no contact email: the mail gets the footer instead of a Reply-To.
     */
    public static function store(string $name, ?string $email, ?string $phone): self
    {
        $name = trim($name);
        if ($name === '' || preg_match('/[\x00-\x1F\x7F]/', $name) === 1) {
            throw new \InvalidArgumentException('the store name cannot head a mail');
        }
        $email = strtolower(trim((string) $email));
        if ($email !== '' && MailAddress::deliverable($email)) {
            return new self($name, $email, '');
        }
        $phone = trim((string) $phone);
        if ($phone !== '') {
            return new self($name, null, 'To reach ' . $name . ', call ' . $phone . '.');
        }

        return new self($name, null, 'To reach ' . $name . ', visit the store.');
    }

    public function sign(string $body): string
    {
        if ($this->footer === '') {
            return $body;
        }

        return rtrim($body, "\r\n") . "\n\n" . $this->footer . "\n";
    }
}
