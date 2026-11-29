<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Password;

use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Shared\Tenant\TenantRecord;

/**
 * The link mailed to a new sign-in address. It works only for the account
 * that asked, signed in: the mailbox proves the address, the session proves
 * the account. The GET shows a button and changes nothing, so a mail
 * scanner that follows the link cannot spend it.
 */
final class EmailChangeController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly Actor $actor,
        private readonly JournalAudit $audit,
        private readonly EmailChangeRequest $changes,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/email-change/([A-Za-z0-9_-]{43})', ['GET'])]
    public function show(string $slug, #[\SensitiveParameter] string $token): void
    {
        $this->render($this->app->open($slug, true), $token, null);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/email-change/([A-Za-z0-9_-]{43})', ['POST'])]
    public function confirm(string $slug, #[\SensitiveParameter] string $token): void
    {
        $this->app->checkCsrf();
        $tenant = $this->app->open($slug, true);
        $email = '';
        try {
            $this->audit->within(function () use ($tenant, $token, &$email): void {
                $email = $this->changes->confirm($tenant, $this->kind(), $this->actor->account(), $token);
                $this->audit->record('email.change', 'account', $this->actor->account());
            });
        } catch (\InvalidArgumentException $error) {
            $this->render($tenant, $token, $error->getMessage());

            return;
        }
        $this->app->signOut();
        $this->app->redirect('/?email=' . rawurlencode($email), 'Sign-in email changed. Sign in with your new email.');
    }

    private function render(TenantRecord $tenant, #[\SensitiveParameter] string $token, ?string $error): void
    {
        $pending = $this->changes->pending($tenant, $this->kind(), $this->actor->account(), $token);
        if ($pending === null && ($error === null || $error === '')) {
            $error = EmailChanges::EXPIRED;
        }
        $this->app->show('Feature/Password/email-change', [
            'title' => 'Confirm sign-in email',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'token' => $token,
            'pendingEmail' => $pending,
            'error' => $error,
        ]);
    }

    private function kind(): string
    {
        return $this->actor->role() === 'owner' ? 'owner' : 'staff';
    }
}
