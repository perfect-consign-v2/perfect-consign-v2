<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

/**
 * Platform mail (signup, the admin reset, job notices): the one transport,
 * sent as "Perfect Consign" unless a store is named as the sender. Never the
 * store Settings Gmail row.
 */
final class PlatformMailbox
{
    public function __construct(
        private readonly OutboundMail $mail,
        private readonly PlatformOperatorNotice $notices,
    ) {
    }

    public function ready(): bool
    {
        return $this->mail->configured();
    }

    /**
     * Sends now, and tells the platform admin when the send fails. Null when the
     * mail was handed to the transport; the reason when a safety check stopped it.
     */
    public function send(
        string $to,
        string $subject,
        #[\SensitiveParameter] string $body,
        string $purpose,
        ?SenderIdentity $sender = null,
    ): ?string {
        try {
            return $this->mail->deliver($to, $subject, $body, $sender);
        } catch (\Throwable $error) {
            $this->notices->mailFailed($purpose, $error);
            throw $error;
        }
    }

    /**
     * One try from the outbox worker. A failure is thrown without telling the
     * platform admin: the worker tries again by platform.mail_rules and tells
     * the admin once mail has been failing for a while.
     */
    public function attempt(string $to, string $subject, string $body): ?string
    {
        return $this->mail->deliver($to, $subject, $body);
    }
}
