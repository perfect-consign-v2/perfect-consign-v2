<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Mall;

use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\MallApp;

/**
 * Settings → Mail (owner): whether the store's mail goes only to the owner for
 * now, and the mail that was not sent because of it.
 */
final class HeldMailController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly HeldMail $mail,
        private readonly MallClock $clock,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/settings/mail', ['GET'])]
    public function show(string $slug): void
    {
        $tenant = $this->app->open($slug, true);
        $held = [];
        foreach ($this->mail->held() as $row) {
            $held[] = [
                'address' => $row['address'],
                'subject' => $row['subject'],
                'at' => $this->clock->localTime($row['held_at']),
            ];
        }
        $this->app->show('Feature/Mall/held-mail', [
            'title' => 'Mail',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'settingsPart' => 'mail',
            'ownerOnly' => $this->mail->ownerOnly(),
            'held' => $held,
        ]);
    }
}
