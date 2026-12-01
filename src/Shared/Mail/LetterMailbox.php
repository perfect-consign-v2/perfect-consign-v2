<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use PerfectConsign\Feature\Mall\ReceiptMailSettings;

/**
 * A store's mail: it goes out under the store's name, with replies going to
 * the store's contact email (ReceiptMailSettings::sender), through the one
 * platform transport. Stores never set up mail. The caller is inside the
 * store's role.
 */
class LetterMailbox implements LetterSender
{
    public function __construct(
        private readonly ReceiptMailSettings $settings,
        private readonly OutboundMail $mail,
    ) {
    }

    /**
     * False only when the platform's mail is not set up (STALL_MAIL_TRANSPORT).
     */
    public function ready(): bool
    {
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
        return $this->mail->deliver($to, $subject, $body, $this->settings->sender());
    }
}
