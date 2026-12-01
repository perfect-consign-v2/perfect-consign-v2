<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\MailDeliveryFailed;
use PerfectConsign\Shared\Mail\PlatformMailbox;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PerfectConsign\Shared\Tenant\TenantRecord;
use PDO;
use Psr\Log\LoggerInterface;

/**
 * Mails a password reset link. The store's own mailbox sends it when the store
 * has set one up; otherwise the platform mailbox does, as it does for sign-up
 * and the admin reset, so a store that has not set up mail yet can still let
 * someone back in. Only when neither can send is the operator told.
 */
final class ResetLetter
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly DatabaseRole $roles,
        private readonly ResetTokens $tokens,
        private readonly LetterMailbox $mailbox,
        private readonly PlatformMailbox $platformMail,
        private readonly LoggerInterface $logger,
        private readonly PlatformOperatorNotice $notices,
    ) {
    }

    public function sendReset(TenantRecord $tenant, LoginAccount $account, string $origin, LoginAccounts $accounts): bool
    {
        try {
            $account = $accounts->forReset($account);
            if ($account === null) {
                return true;
            }
            $via = $this->mailboxFor($tenant);
            if ($via === null) {
                $this->logger->error('no mailbox can send the password reset', ['slug' => $tenant->slug]);
                $this->notices->mailFailed(
                    'no mailbox can send the password reset',
                    new \RuntimeException('Neither the store nor the platform has a mailbox set up.'),
                    ['slug' => $tenant->slug],
                );

                return true;
            }

            if (!$this->deliver($tenant, $account, $origin, $via)) {
                $this->notices->mailFailed('password reset mail was refused', new \RuntimeException('password reset mail was refused'), [
                    'slug' => $tenant->slug,
                ]);
            }

            return true;
        } catch (\Throwable $error) {
            $this->logger->error('the reset mailbox could not be read', MailDeliveryFailed::context($error, [
                'slug' => $tenant->slug,
                'error' => $error->getMessage(),
            ]));
            $this->notices->mailFailed('the reset mailbox could not be read', $error, [
                'slug' => $tenant->slug,
            ]);

            return true;
        }
    }

    /**
     * The store's own mailbox when it is set up, otherwise the platform
     * mailbox when that is, otherwise null. Throws when the store's mail
     * settings cannot be read.
     */
    private function mailboxFor(TenantRecord $tenant): LetterMailbox|PlatformMailbox|null
    {
        $this->enter($tenant);
        try {
            if ($this->mailbox->ready()) {
                return $this->mailbox;
            }
        } finally {
            $this->roles->reset();
        }

        return $this->platformMail->ready() ? $this->platformMail : null;
    }

    public function deliver(TenantRecord $tenant, LoginAccount $account, string $origin, LetterMailbox|PlatformMailbox $via): bool
    {
        if (preg_match('#\Ahttps?://[A-Za-z0-9.-]+(?::[0-9]{1,5})?\z#', $origin) !== 1) {
            $this->logger->error('reset link origin is missing', ['slug' => $tenant->slug]);

            return false;
        }
        $token = $this->tokens->issue($tenant, $account);
        $this->enter($tenant);
        try {
            $via->send(
                $account->email,
                'Reset your password',
                $this->letter($tenant, $account, $origin, $token),
                'password reset mail was refused',
            );
        } catch (\Throwable $error) {
            $this->logger->error('password reset mail was refused', MailDeliveryFailed::context($error, [
                'slug' => $tenant->slug,
                'message' => $error->getMessage(),
            ]));

            return false;
        } finally {
            $this->roles->reset();
        }

        return true;
    }

    private function enter(TenantRecord $tenant): void
    {
        if (preg_match('/^tenant_[0-9a-f]{32}$/', $tenant->schema) !== 1) {
            throw new \RuntimeException('the mall schema is not usable');
        }
        $this->roles->reset();
        if ($this->pdo->exec('SET search_path TO ' . $tenant->schema . ', pg_catalog, extensions') === false) {
            throw new \RuntimeException('the mall schema could not be used');
        }
        $this->roles->assume($tenant->role);
    }

    private function letter(TenantRecord $tenant, LoginAccount $account, string $origin, #[\SensitiveParameter] string $token): string
    {
        $link = $origin . '/' . $tenant->slug . '/reset/' . $token;

        return 'A password reset was requested for ' . $account->username . ' at ' . $tenant->displayName . ".\n\n"
            . "Open this link within 30 minutes:\n"
            . $link . "\n\n"
            . "If you did not ask, you can ignore this message.\n";
    }
}
