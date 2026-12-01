<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\LetterSender;
use PerfectConsign\Shared\Mail\PlatformMailbox;

/**
 * The mailbox account mail goes out through (a password reset, a sign-in email
 * change): the store's own mailbox when the store has set one up, otherwise the
 * platform mailbox, as sign-up and the admin reset use, so a store that has not
 * set up mail can still let someone back in or move their sign-in. Either way
 * the letter reads as coming from the store. The caller is inside the store's
 * role, since the store's mail settings are read from its schema.
 */
final class AccountMailbox implements LetterSender
{
    public function __construct(
        private readonly LetterMailbox $store,
        private readonly PlatformMailbox $platform,
    ) {
    }

    /**
     * False only when neither the store nor the platform has a mailbox set up.
     * Throws when the store's mail settings cannot be read.
     */
    public function ready(): bool
    {
        return $this->store->ready() || $this->platform->ready();
    }

    public function send(string $to, string $subject, #[\SensitiveParameter] string $body, string $purpose): ?string
    {
        if ($this->store->ready()) {
            return $this->store->send($to, $subject, $body, $purpose);
        }

        return $this->platform->send($to, $subject, $body, $purpose, $this->store->sender());
    }
}
