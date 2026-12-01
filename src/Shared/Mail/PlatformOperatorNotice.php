<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use Psr\Log\LoggerInterface;

/**
 * Emails STALL_PLATFORM_ADMIN_EMAIL when mail or a server fault needs an operator.
 * Uses the one platform transport (MailSettings), never the store Gmail row, so a bad store password can still alert.
 * A repeat of the same alert (same subject and origin) inside OperatorAlertThrottle::WINDOW_SECONDS
 * is held back and counted; the next one sent says how many were held.
 */
final class PlatformOperatorNotice
{
    private static bool $sending = false;

    public function __construct(
        private readonly LoggerInterface $logger,
        private readonly OperatorAlertThrottle $throttle = new OperatorAlertThrottle(),
        private readonly MailSettings $settings = new MailSettings(),
    ) {
    }

    /**
     * @param array<string, mixed> $context
     */
    public function mailFailed(string $purpose, \Throwable $error, array $context = []): void
    {
        $context = MailDeliveryFailed::context($error, $context);
        $context['message'] = $error->getMessage();
        $this->logger->error($purpose, $context);
        $lines = [
            'Perfect Consign could not send mail.',
            '',
            'Purpose: ' . $purpose,
            'Error: ' . $error->getMessage(),
        ];
        foreach ($this->smtpLines($error) as $line) {
            $lines[] = $line;
        }
        foreach ($this->contextLines($context) as $line) {
            $lines[] = $line;
        }
        $this->alert(
            'Perfect Consign: mail delivery failed',
            implode("\n", $lines) . "\n",
            implode('|', ['mail', $purpose, $error::class, ...$this->smtpFingerprint($error)]),
        );
    }

    /**
     * @return list<string>
     */
    private function smtpFingerprint(\Throwable $error): array
    {
        if (!$error instanceof MailDeliveryFailed) {
            return [];
        }

        return [(string) $error->status(), $error->stage()];
    }

    /**
     * @return list<string>
     */
    private function smtpLines(\Throwable $error): array
    {
        if (!$error instanceof MailDeliveryFailed) {
            return [];
        }
        $lines = [
            'SMTP status: ' . (string) $error->status(),
            'SMTP stage: ' . $error->stage(),
        ];
        if ($error->reply() !== '') {
            $lines[] = 'SMTP reply: ' . $error->reply();
        }

        return $lines;
    }

    /**
     * @param array<string, mixed> $context
     * @return list<string>
     */
    private function contextLines(array $context): array
    {
        $lines = [];
        foreach ($context as $key => $value) {
            if (in_array($key, ['message', 'status', 'stage', 'reply'], true)) {
                continue;
            }
            if (!is_scalar($value) && $value !== null) {
                continue;
            }
            $lines[] = $key . ': ' . (string) $value;
        }

        return $lines;
    }

    /**
     * Caller must log first. This only emails the platform admin.
     *
     * @param array<string, mixed> $context
     */
    public function serverFailed(string $summary, array $context = []): void
    {
        $lines = [
            'Perfect Consign hit a server error.',
            '',
            'Summary: ' . $summary,
        ];
        foreach (['request_id', 'method', 'path', 'file', 'line', 'message'] as $key) {
            if (!array_key_exists($key, $context)) {
                continue;
            }
            $value = $context[$key];
            if (is_scalar($value) || $value === null) {
                $lines[] = $key . ': ' . (string) $value;
            }
        }
        if (isset($context['trace']) && is_string($context['trace']) && $context['trace'] !== '') {
            $lines[] = '';
            $lines[] = 'Trace:';
            $lines[] = $context['trace'];
        }
        $this->alert(
            'Perfect Consign: server error',
            implode("\n", $lines) . "\n",
            implode('|', ['server', $summary, self::scalar($context['file'] ?? ''), self::scalar($context['line'] ?? '')]),
        );
    }

    private static function scalar(mixed $value): string
    {
        return is_scalar($value) ? (string) $value : '';
    }

    /**
     * True when the notice was sent, or when there is no platform admin address.
     * False when a notice is already in flight. A failed send throws.
     */
    public function reportJobs(string $subject, string $body): bool
    {
        if (self::$sending) {
            return false;
        }
        $to = self::adminAddress();
        if ($to === null) {
            return true;
        }
        self::$sending = true;
        try {
            $this->deliver($to, $subject, $body);
        } finally {
            self::$sending = false;
        }

        return true;
    }

    private function alert(string $subject, string $body, string $fingerprint): void
    {
        if (self::$sending) {
            $this->logger->error('platform operator notice skipped while one is already sending');

            return;
        }
        $to = self::adminAddress();
        if ($to === null) {
            return;
        }
        self::$sending = true;
        try {
            $held = $this->throttle->admit($fingerprint, time());
            if ($held === null) {
                $this->logger->info('platform operator notice held back as a repeat', ['subject' => $subject]);

                return;
            }
            if ($held > 0) {
                $body .= "\n" . $held . " more like this were held back since the last one was sent.\n";
            }
            $this->deliver($to, $subject, $body);
        } catch (\Throwable $error) {
            $this->logger->error(
                'platform operator notice was not sent',
                MailDeliveryFailed::context($error, [
                    'message' => $error->getMessage(),
                ]),
            );
        } finally {
            self::$sending = false;
        }
    }

    /**
     * Straight to the transport, past the safety lists: an alert goes only to
     * STALL_PLATFORM_ADMIN_EMAIL, which the owner set, and the alert that
     * matters most is the one sent when the database cannot be reached.
     */
    private function deliver(string $to, string $subject, string $body): void
    {
        if (!MailAddress::deliverable($to) || str_contains($subject, "\r") || str_contains($subject, "\n")) {
            throw new \InvalidArgumentException('mail was refused');
        }
        $sender = SenderIdentity::platform();
        $this->settings->transport($this->logger)->send(new MailMessage($to, $subject, $sender->sign($body), $sender));
    }

    /**
     * STALL_PLATFORM_ADMIN_EMAIL, lowercased, or null when it is missing or not an address.
     */
    public static function adminAddress(): ?string
    {
        $email = getenv('STALL_PLATFORM_ADMIN_EMAIL');
        if (!is_string($email)) {
            return null;
        }
        $email = strtolower(trim($email));
        if ($email === '' || preg_match('/^[^@\s]+@[^@\s]+\.[^@\s]+$/', $email) !== 1) {
            return null;
        }

        return $email;
    }
}
