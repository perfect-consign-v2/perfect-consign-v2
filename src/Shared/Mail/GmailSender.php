<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use Psr\Log\LoggerInterface;

final class GmailSender
{
    public function __construct(
        private readonly PlatformOperatorNotice $notices,
        private readonly LoggerInterface $logger,
    ) {
    }

    /**
     * @param array{host: string, port: int, username: string, password: string, from: string} $account
     */
    public function send(
        array $account,
        string $to,
        string $subject,
        #[\SensitiveParameter] string $body,
        string $purpose,
        ?SenderIdentity $sender = null,
    ): void {
        if ($sender !== null) {
            $body = $sender->sign($body);
        }
        try {
            (new SmtpClient(
                $account['host'],
                $account['port'],
                $account['username'],
                $account['password'],
                $account['from'],
                $this->logger,
            ))->send($to, $subject, $body, $sender);
        } catch (MailDeliveryFailed $failed) {
            $this->notices->mailFailed($purpose, $failed, [
                'from' => $account['from'],
            ]);
            throw $failed;
        } catch (\Throwable $error) {
            $wrapped = new \RuntimeException('smtp send failed', 0, $error);
            $this->notices->mailFailed($purpose, $wrapped, [
                'from' => $account['from'],
            ]);
            throw $wrapped;
        }
    }
}
