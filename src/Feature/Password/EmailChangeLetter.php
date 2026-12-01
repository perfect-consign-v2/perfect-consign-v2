<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\MailDeliveryFailed;
use PerfectConsign\Shared\Mail\MailFallback;
use PerfectConsign\Shared\Tenant\TenantRecord;
use Psr\Log\LoggerInterface;

/**
 * The two letters an email change sends: the confirm link to the new address,
 * and a notice to the address in use now, so a change someone else started on
 * a signed-in browser does not go unseen. They go out under the store's name
 * through the one platform transport (LetterMailbox).
 * The confirm letter holds a live link, so it is only ever sent now; the
 * notice holds none, so a passing failure files it for the worker to try again
 * (MailFallback).
 * Runs with the mall role, which is what reads the store's mail settings.
 */
final class EmailChangeLetter
{
    public const NO_MAIL = 'Mail is not set up yet, so a new sign-in email cannot be confirmed.';

    public const REFUSED = 'The confirmation email could not be sent. Try again.';

    public function __construct(
        private readonly DatabaseRole $roles,
        private readonly LetterMailbox $mailbox,
        private readonly LoggerInterface $logger,
        private readonly MailFallback $fallback,
    ) {
    }

    public function ready(TenantRecord $tenant): bool
    {
        $this->roles->assume($tenant->role);

        return $this->mailbox->ready();
    }

    public function send(
        TenantRecord $tenant,
        string $username,
        string $current,
        string $next,
        string $origin,
        #[\SensitiveParameter] string $token,
    ): void {
        if (preg_match('#\Ahttps?://[A-Za-z0-9.-]+(?::[0-9]{1,5})?\z#', $origin) !== 1) {
            $this->logger->error('email change link origin is missing', ['slug' => $tenant->slug]);
            throw new \InvalidArgumentException(self::REFUSED);
        }
        $this->roles->assume($tenant->role);
        try {
            $this->mailbox->send(
                $next,
                'Confirm your new sign-in email',
                'A change of sign-in email was asked for ' . $username . ' at ' . $tenant->displayName . ".\n\n"
                . "Sign in, then open this link within 30 minutes to use this address:\n"
                . $origin . '/' . $tenant->slug . '/email-change/' . $token . "\n\n"
                . "If you did not ask, ignore this message. Nothing changes until the link is used.\n",
                'email change mail was refused',
            );
            if ($current !== '') {
                $this->fallback->send(
                    $this->mailbox,
                    $tenant->slug,
                    $current,
                    'Your sign-in email may change',
                    'Someone signed in as ' . $username . ' at ' . $tenant->displayName
                    . ' asked to move this sign-in to ' . $next . ".\n\n"
                    . "Nothing changes until that address confirms. If this was not you, change your password now.\n",
                    'email change notice was refused',
                );
            }
        } catch (\Throwable $error) {
            $this->logger->error('email change mail was refused', MailDeliveryFailed::context($error, [
                'slug' => $tenant->slug,
                'message' => $error->getMessage(),
            ]));
            throw new \InvalidArgumentException(self::REFUSED);
        }
    }
}
