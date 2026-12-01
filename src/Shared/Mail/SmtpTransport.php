<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use Psr\Log\LoggerInterface;

/**
 * Sends through an SMTP submission server with STARTTLS (SmtpClient): the
 * owner's own mail server now, and Postmark's SMTP server if it is ever used
 * that way. Any failure that is not an SMTP error reply becomes "smtp send
 * failed", which is tried again.
 */
final class SmtpTransport implements MailTransport
{
    /**
     * @param array{host: string, port: int, username: string, password: string, from: string} $account
     */
    public function __construct(
        #[\SensitiveParameter] private readonly array $account,
        private readonly LoggerInterface $logger,
    ) {
    }

    public function name(): string
    {
        return 'smtp';
    }

    public function send(MailMessage $message): void
    {
        try {
            (new SmtpClient(
                $this->account['host'],
                $this->account['port'],
                $this->account['username'],
                $this->account['password'],
                $this->account['from'],
                $this->logger,
            ))->send($message->to, $message->subject, $message->body, $message->sender);
        } catch (MailDeliveryFailed $failed) {
            throw $failed;
        } catch (\Throwable $failed) {
            throw new \RuntimeException('smtp send failed', 0, $failed);
        }
    }
}
