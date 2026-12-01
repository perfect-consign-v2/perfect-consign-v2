<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

/**
 * How a mail leaves the platform. STALL_MAIL_TRANSPORT picks one for every
 * mail, the platform's and every store's (MailSettings). The safety checks run
 * before a transport is reached (OutboundMail); a transport only delivers.
 *
 * A transport throws MailDeliveryFailed when the mail server answered with an
 * error (permanent() says whether the address itself was refused), and a
 * RuntimeException for any other failure, which is always worth trying again.
 */
interface MailTransport
{
    public function name(): string;

    public function send(MailMessage $message): void;
}
