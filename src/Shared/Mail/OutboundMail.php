<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use Psr\Log\LoggerInterface;

/**
 * The one door every mail leaves through, the platform's and every store's.
 * It checks the address and subject, runs the safety checks (MailGate) and
 * hands the mail to the transport STALL_MAIL_TRANSPORT picks (MailSettings).
 *
 * A mail a safety check stops is not an error: deliver() returns the reason in
 * plain words, the mail is logged, and a copy goes to STALL_MAIL_FILE when one
 * is set. The person who caused it sees the same screen as when it is sent.
 */
final class OutboundMail
{
    public const SMTP_NOT_CONFIGURED = MailSettings::NOT_SET_UP;

    /** @var null|\Closure(string, string, string): void */
    private ?\Closure $delivery = null;

    public function __construct(
        private readonly LoggerInterface $logger,
        private readonly MailGate $gate,
        private readonly MailSettings $settings = new MailSettings(),
    ) {
    }

    /**
     * Test seam. Production leaves this unset and delivers the message.
     *
     * @param \Closure(string, string, string): void $delivery
     */
    public function useDelivery(\Closure $delivery): void
    {
        $this->delivery = $delivery;
    }

    public function configured(): bool
    {
        return $this->settings->configured();
    }

    public function captured(): bool
    {
        return $this->settings->transportName() === 'file';
    }

    public function transportName(): ?string
    {
        return $this->settings->transportName();
    }

    /**
     * deliver(), with a failure logged before it is thrown again.
     */
    public function send(string $to, string $subject, string $body, ?SenderIdentity $sender = null): ?string
    {
        try {
            return $this->deliver($to, $subject, $body, $sender);
        } catch (MailDeliveryFailed | \InvalidArgumentException | \RuntimeException $failed) {
            $this->logger->error($failed->getMessage(), MailDeliveryFailed::context($failed));
            throw $failed;
        }
    }

    /**
     * Null when the mail was handed to the transport; the reason when a safety
     * check stopped it. Platform mail goes out as "Perfect Consign" unless a
     * sender is named.
     */
    public function deliver(string $to, string $subject, string $body, ?SenderIdentity $sender = null): ?string
    {
        if ($this->delivery !== null) {
            ($this->delivery)($to, $subject, $body);

            return null;
        }
        $message = $this->message($to, $subject, $body, $sender ?? SenderIdentity::platform());
        $held = $this->hold($message);
        if ($held !== null) {
            return $held;
        }
        $this->settings->transport($this->logger)->send($message);

        return null;
    }

    /**
     * The safety checks alone, for a store still sending through its own Gmail
     * account (GmailSender) until that choice is removed. Null when the mail
     * may go; the reason, already logged and copied to the mail file, when not.
     */
    public function holdBack(string $to, string $subject, string $body, SenderIdentity $sender): ?string
    {
        if ($this->delivery !== null) {
            return null;
        }

        return $this->hold($this->message($to, $subject, $body, $sender));
    }

    private function message(string $to, string $subject, string $body, SenderIdentity $sender): MailMessage
    {
        if ($this->unsafe($subject) || !MailAddress::deliverable($to)) {
            throw new \InvalidArgumentException('mail was refused');
        }

        return new MailMessage($to, $subject, $sender->sign($body), $sender);
    }

    private function hold(MailMessage $message): ?string
    {
        $reason = $this->gate->refusal($message->to);
        if ($reason === null) {
            return null;
        }
        $this->logger->info('mail was not sent', [
            'reason' => $reason,
            'to' => $message->to,
            'subject' => $message->subject,
        ]);
        $file = $this->settings->noteFile();
        if ($file !== null) {
            try {
                $file->note($message, $reason);
            } catch (\RuntimeException $error) {
                $this->logger->warning('a stopped mail could not be copied to the mail file', [
                    'message' => $error->getMessage(),
                ]);
            }
        }

        return $reason;
    }

    private function unsafe(string $value): bool
    {
        return str_contains($value, "\r") || str_contains($value, "\n");
    }
}
