<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use PerfectConsign\Feature\Mall\ReceiptMailSettings;

/**
 * A store's mail: it goes out under the store's name, with replies going to
 * the store's contact email (ReceiptMailSettings::sender). It leaves through
 * the one platform transport, or the store's own Gmail account while a store
 * still has that set up. The caller is inside the store's role.
 */
class LetterMailbox implements LetterSender
{
    public function __construct(
        private readonly ReceiptMailSettings $settings,
        private readonly OutboundMail $mail,
        private readonly GmailSender $gmail,
    ) {
    }

    public function ready(): bool
    {
        if ($this->mail->captured()) {
            if ($this->settings->via() === 'gmail' && $this->settings->hasGmailPassword()) {
                return $this->settings->gmail() !== null;
            }

            return true;
        }
        if ($this->settings->via() === 'gmail') {
            return $this->settings->gmail() !== null;
        }

        return $this->mail->configured();
    }

    public function sender(): SenderIdentity
    {
        return $this->settings->sender();
    }

    public function send(
        string $to,
        string $subject,
        #[\SensitiveParameter] string $body,
        string $purpose = 'vendor letter mail was refused',
    ): ?string {
        $sender = $this->settings->sender();
        if ($this->settings->via() === 'gmail' && !$this->mail->captured()) {
            $held = $this->mail->holdBack($to, $subject, $body, $sender);
            if ($held !== null) {
                return $held;
            }
            $this->gmail($to, $subject, $body, $purpose, $sender);

            return null;
        }

        return $this->mail->deliver($to, $subject, $body, $sender);
    }

    private function gmail(string $to, string $subject, string $body, string $purpose, SenderIdentity $sender): void
    {
        $account = $this->settings->gmail();
        if ($account === null) {
            throw new \RuntimeException('Gmail is not set up');
        }
        $this->gmail->send($account, $to, $subject, $body, $purpose, $sender);
    }
}
