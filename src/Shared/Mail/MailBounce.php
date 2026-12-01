<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use PerfectConsign\Shared\Database\Statements;

/**
 * An address the receiving mail server refused at RCPT TO. It goes on the
 * platform's do-not-send list (platform.mail_suppressions), which every send
 * checks, and the store's consignor with that email is marked bounced, which
 * the store's own screens and letter lists read. Runs inside the store's role.
 */
final class MailBounce
{
    public function __construct(private readonly Statements $statements)
    {
    }

    public function mark(string $email): void
    {
        $this->statements->bound(
            'SELECT platform.suppress_mail_address(?::text, ?::text, ?::text) AS done',
            [$email, 'bounce', 'the receiving mail server refused the address']
        );
        $this->statements->change(
            'UPDATE vendors SET email_bounced = true WHERE lower(email) = lower(?)',
            [$email]
        );
    }
}
